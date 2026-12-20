import Darwin
import Foundation
import IOKit
import IOKit.ps
import PadDeckKit

/// Samples CPU, memory, GPU, network, disks, battery and thermal state with public macOS APIs.
///
/// Rates (CPU, network) are deltas against the previous call, so call `sample()` at a steady interval.
/// Not thread-safe: use it from one queue.
public final class SystemStatsSampler {
    private struct CoreTicks {
        var user: UInt32, system: UInt32, idle: UInt32, nice: UInt32
    }

    private let host = mach_host_self()
    private var previousTicks: [CoreTicks] = []
    private var previousNetwork: (received: UInt64, sent: UInt64, time: TimeInterval)?
    private var cachedDisks: [DiskStats] = []
    private var disksSampledAt = Date.distantPast
    private lazy var gpuServices: [(service: io_object_t, name: String)] = findGPUs()

    public init() {}

    deinit {
        for gpu in gpuServices { IOObjectRelease(gpu.service) }
    }

    public func sample() -> SystemStats {
        let now = Date()
        if now.timeIntervalSince(disksSampledAt) > 30 {
            cachedDisks = sampleDisks()
            disksSampledAt = now
        }
        return SystemStats(
            timestamp: now,
            cpu: sampleCPU(),
            memory: sampleMemory(),
            gpu: sampleGPU(),
            network: sampleNetwork(),
            disks: cachedDisks,
            battery: sampleBattery(),
            thermal: thermalLevel(),
            loadAverage: loadAverage(),
            uptime: uptime()
        )
    }

    // MARK: CPU

    private func sampleCPU() -> CPUStats {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else {
            return CPUStats(usage: 0, user: 0, system: 0, cores: [])
        }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }

        let ticks = (0..<Int(cpuCount)).map { core -> CoreTicks in
            let base = core * Int(CPU_STATE_MAX)
            return CoreTicks(user: UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                             system: UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                             idle: UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                             nice: UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
        }
        defer { previousTicks = ticks }
        guard previousTicks.count == ticks.count else {
            return CPUStats(usage: 0, user: 0, system: 0, cores: Array(repeating: 0, count: ticks.count))
        }

        var cores: [Double] = []
        var userSum = 0.0, systemSum = 0.0, totalSum = 0.0
        for (now, before) in zip(ticks, previousTicks) {
            // Counters wrap; wrapping subtraction in UInt32 handles that.
            let user = Double(now.user &- before.user) + Double(now.nice &- before.nice)
            let system = Double(now.system &- before.system)
            let idle = Double(now.idle &- before.idle)
            let total = user + system + idle
            cores.append(total > 0 ? (user + system) / total : 0)
            userSum += user
            systemSum += system
            totalSum += total
        }
        guard totalSum > 0 else { return CPUStats(usage: 0, user: 0, system: 0, cores: cores) }
        return CPUStats(usage: (userSum + systemSum) / totalSum, user: userSum / totalSum, system: systemSum / totalSum,
                        cores: cores)
    }

    // MARK: Memory

    private func sampleMemory() -> MemoryStats {
        let total = ProcessInfo.processInfo.physicalMemory
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        let swapUsed: UInt64 = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 ? swap.xsu_used : 0
        let pressure: MemoryPressure = switch HostInfo.sysctlValue("kern.memorystatus_vm_pressure_level", as: Int32.self) {
        case 2: .warning
        case 4: .critical
        default: .normal
        }
        guard result == KERN_SUCCESS else {
            return MemoryStats(total: total, used: 0, app: 0, wired: 0, compressed: 0, cached: 0, swapUsed: swapUsed,
                               pressure: pressure)
        }

        let page = UInt64(getpagesize())
        let internalPages = UInt64(stats.internal_page_count)
        let purgeable = UInt64(stats.purgeable_count)
        let app = (internalPages > purgeable ? internalPages - purgeable : 0) * page
        let wired = UInt64(stats.wire_count) * page
        let compressed = UInt64(stats.compressor_page_count) * page
        let cached = (UInt64(stats.external_page_count) + purgeable) * page
        return MemoryStats(total: total, used: min(total, app + wired + compressed), app: app, wired: wired,
                           compressed: compressed, cached: cached, swapUsed: swapUsed, pressure: pressure)
    }

    // MARK: GPU

    private func findGPUs() -> [(service: io_object_t, name: String)] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }
        var result: [(io_object_t, String)] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            let model = IORegistryEntryCreateCFProperty(service, "model" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue()
            let name: String
            if let string = model as? String {
                name = string
            } else if let data = model as? Data {
                name = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
            } else {
                name = HostInfo.sysctlString("machdep.cpu.brand_string").map { "\($0) GPU" } ?? "GPU"
            }
            result.append((service, name))
        }
        return result
    }

    private func sampleGPU() -> GPUStats? {
        var best: GPUStats?
        for gpu in gpuServices {
            guard let stats = IORegistryEntryCreateCFProperty(gpu.service, "PerformanceStatistics" as CFString,
                                                              kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] else {
                continue
            }
            let percent = (stats["Device Utilization %"] as? NSNumber)
                ?? (stats["GPU Activity(%)"] as? NSNumber)
                ?? (stats["Renderer Utilization %"] as? NSNumber)
            guard let percent else { continue }
            let usage = min(1, max(0, percent.doubleValue / 100))
            if best == nil || usage > best!.usage {
                best = GPUStats(name: gpu.name, usage: usage)
            }
        }
        return best
    }

    // MARK: Network

    private func sampleNetwork() -> NetworkStats {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else {
            return NetworkStats(interface: nil, receivedPerSecond: 0, sentPerSecond: 0, totalReceived: 0, totalSent: 0)
        }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 else {
            return NetworkStats(interface: nil, receivedPerSecond: 0, sentPerSecond: 0, totalReceived: 0, totalSent: 0)
        }

        var received: UInt64 = 0
        var sent: UInt64 = 0
        var busiest: (name: String, bytes: UInt64)?
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    var nameBuffer = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
                    // Count physical interfaces only (en*). Tunnels (utun) would count VPN traffic twice.
                    if message.ifm_flags & IFF_UP != 0, if_indextoname(UInt32(message.ifm_index), &nameBuffer) != nil {
                        let name = String(nulTerminated: nameBuffer)
                        if name.hasPrefix("en") {
                            let inBytes = message.ifm_data.ifi_ibytes
                            let outBytes = message.ifm_data.ifi_obytes
                            received &+= inBytes
                            sent &+= outBytes
                            if busiest == nil || inBytes + outBytes > busiest!.bytes {
                                busiest = (name, inBytes + outBytes)
                            }
                        }
                    }
                }
                offset += Int(header.ifm_msglen)
            }
        }

        let now = ProcessInfo.processInfo.systemUptime
        var receivedRate = 0.0
        var sentRate = 0.0
        if let previous = previousNetwork, now > previous.time, received >= previous.received, sent >= previous.sent {
            let elapsed = now - previous.time
            receivedRate = Double(received - previous.received) / elapsed
            sentRate = Double(sent - previous.sent) / elapsed
        }
        previousNetwork = (received, sent, now)
        return NetworkStats(interface: busiest?.name, receivedPerSecond: receivedRate, sentPerSecond: sentRate,
                            totalReceived: received, totalSent: sent)
    }

    // MARK: Disks

    private func sampleDisks() -> [DiskStats] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                      .volumeAvailableCapacityForImportantUsageKey, .volumeIsInternalKey,
                                      .volumeIsLocalKey, .volumeIsBrowsableKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                            options: [.skipHiddenVolumes]) ?? []
        return volumes.compactMap { url -> DiskStats? in
            // Network volumes can block for seconds; leave them out.
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.volumeIsLocal == true, values.volumeIsBrowsable == true,
                  let total = values.volumeTotalCapacity, total > 0 else { return nil }
            let available = values.volumeAvailableCapacityForImportantUsage.map { UInt64(max(0, $0)) }
                ?? UInt64(max(0, values.volumeAvailableCapacity ?? 0))
            return DiskStats(name: values.volumeName ?? url.lastPathComponent, mountPoint: url.path,
                             total: UInt64(total), available: min(available, UInt64(total)),
                             isInternal: values.volumeIsInternal ?? false)
        }
    }

    // MARK: Battery, thermal, load, uptime

    private func sampleBattery() -> BatteryStats? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
            let maximum = description[kIOPSMaxCapacityKey] as? Int ?? 100
            let charging = description[kIOPSIsChargingKey] as? Bool ?? false
            let pluggedIn = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let minutes = charging ? description[kIOPSTimeToFullChargeKey] as? Int : description[kIOPSTimeToEmptyKey] as? Int
            return BatteryStats(level: maximum > 0 ? min(1, Double(current) / Double(maximum)) : 0,
                                isCharging: charging, isPluggedIn: pluggedIn,
                                minutesRemaining: (minutes ?? -1) > 0 ? minutes : nil)
        }
        return nil
    }

    private func thermalLevel() -> ThermalLevel {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .nominal
        }
    }

    private func loadAverage() -> [Double] {
        var loads = [Double](repeating: 0, count: 3)
        return getloadavg(&loads, 3) == 3 ? loads : []
    }

    /// Wall-clock time since boot, including sleep.
    private func uptime() -> TimeInterval {
        guard let boot = HostInfo.sysctlValue("kern.boottime", as: timeval.self) else {
            return ProcessInfo.processInfo.systemUptime
        }
        let bootDate = Date(timeIntervalSince1970: TimeInterval(boot.tv_sec) + TimeInterval(boot.tv_usec) / 1_000_000)
        return Date().timeIntervalSince(bootDate)
    }
}
