import Darwin
import Foundation
import PadDeckKit
import SystemConfiguration

/// Facts about this Mac: names, addresses, hardware.
public enum HostInfo {
    /// The name shown in Finder's sidebar, e.g. "Jane’s MacBook Pro".
    public static var computerName: String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? ProcessInfo.processInfo.hostName
    }

    /// The Bonjour host name, e.g. `Janes-MacBook-Pro.local`.
    public static var localHostName: String? {
        guard let name = SCDynamicStoreCopyLocalHostName(nil) as String? else { return nil }
        return name + ".local"
    }

    /// IPv4 addresses an iPad can reach: LAN interfaces first, then Tailscale (100.64/10 on a `utun`).
    public static func reachableIPv4Addresses() -> [String] {
        var lan: [String] = []
        var tailscale: [String] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let flags = Int32(entry.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let name = String(cString: entry.ifa_name)
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0,
                              NI_NUMERICHOST) == 0 else { continue }
            let ip = String(nulTerminated: host)
            if name.hasPrefix("en") || name.hasPrefix("bridge") {
                if PairingLink.isAllowedHost(ip) { lan.append(ip) }
            } else if name.hasPrefix("utun"), ip.hasPrefix("100."), PairingLink.isAllowedHost(ip) {
                tailscale.append(ip)
            }
        }
        return lan + tailscale
    }

    /// Hosts to put in a pairing link: IPs, then the `.local` name.
    public static func pairingHosts() -> [String] {
        var hosts = reachableIPv4Addresses()
        if let local = localHostName { hosts.append(local) }
        return hosts
    }

    public static func machineInfo() -> MachineInfo {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return MachineInfo(
            computerName: computerName,
            model: sysctlString("hw.model") ?? "Mac",
            chip: sysctlString("machdep.cpu.brand_string") ?? "Unknown chip",
            cores: ProcessInfo.processInfo.activeProcessorCount,
            memory: ProcessInfo.processInfo.physicalMemory,
            osVersion: "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        )
    }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(nulTerminated: buffer)
    }

    static func sysctlValue<T>(_ name: String, as type: T.Type) -> T? {
        var value = [UInt8](repeating: 0, count: MemoryLayout<T>.size)
        var size = value.count
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, size == MemoryLayout<T>.size else { return nil }
        return value.withUnsafeBytes { $0.loadUnaligned(as: T.self) }
    }
}

extension String {
    /// Decodes a NUL-terminated C character buffer.
    init(nulTerminated buffer: [CChar]) {
        self = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
