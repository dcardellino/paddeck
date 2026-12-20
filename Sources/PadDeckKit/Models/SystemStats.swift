import Foundation

/// One sample of the Mac's system state, pushed about once a second while a widget shows it.
public struct SystemStats: Codable, Sendable, Equatable {
    public var timestamp: Date
    public var cpu: CPUStats
    public var memory: MemoryStats
    public var gpu: GPUStats?
    public var network: NetworkStats
    public var disks: [DiskStats]
    public var battery: BatteryStats?
    public var thermal: ThermalLevel
    /// 1, 5 and 15 minute load averages.
    public var loadAverage: [Double]
    public var uptime: TimeInterval

    public init(timestamp: Date, cpu: CPUStats, memory: MemoryStats, gpu: GPUStats?, network: NetworkStats,
                disks: [DiskStats], battery: BatteryStats?, thermal: ThermalLevel, loadAverage: [Double],
                uptime: TimeInterval) {
        self.timestamp = timestamp
        self.cpu = cpu
        self.memory = memory
        self.gpu = gpu
        self.network = network
        self.disks = disks
        self.battery = battery
        self.thermal = thermal
        self.loadAverage = loadAverage
        self.uptime = uptime
    }
}

public struct CPUStats: Codable, Sendable, Equatable {
    /// Total usage, 0...1.
    public var usage: Double
    public var user: Double
    public var system: Double
    /// Usage per logical core, 0...1.
    public var cores: [Double]

    public init(usage: Double, user: Double, system: Double, cores: [Double]) {
        self.usage = usage
        self.user = user
        self.system = system
        self.cores = cores
    }
}

public enum MemoryPressure: String, Codable, Sendable {
    case normal, warning, critical
}

public struct MemoryStats: Codable, Sendable, Equatable {
    public var total: UInt64
    /// App memory + wired + compressed, as Activity Monitor counts "Memory Used".
    public var used: UInt64
    public var app: UInt64
    public var wired: UInt64
    public var compressed: UInt64
    public var cached: UInt64
    public var swapUsed: UInt64
    public var pressure: MemoryPressure

    public var usage: Double { total == 0 ? 0 : min(1, Double(used) / Double(total)) }

    public init(total: UInt64, used: UInt64, app: UInt64, wired: UInt64, compressed: UInt64, cached: UInt64,
                swapUsed: UInt64, pressure: MemoryPressure) {
        self.total = total
        self.used = used
        self.app = app
        self.wired = wired
        self.compressed = compressed
        self.cached = cached
        self.swapUsed = swapUsed
        self.pressure = pressure
    }
}

public struct GPUStats: Codable, Sendable, Equatable {
    public var name: String
    /// Device utilization, 0...1.
    public var usage: Double

    public init(name: String, usage: Double) {
        self.name = name
        self.usage = usage
    }
}

public struct NetworkStats: Codable, Sendable, Equatable {
    /// The busiest physical interface, e.g. `en0`.
    public var interface: String?
    public var receivedPerSecond: Double
    public var sentPerSecond: Double
    public var totalReceived: UInt64
    public var totalSent: UInt64

    public init(interface: String?, receivedPerSecond: Double, sentPerSecond: Double, totalReceived: UInt64,
                totalSent: UInt64) {
        self.interface = interface
        self.receivedPerSecond = receivedPerSecond
        self.sentPerSecond = sentPerSecond
        self.totalReceived = totalReceived
        self.totalSent = totalSent
    }
}

public struct DiskStats: Codable, Sendable, Equatable, Identifiable {
    public var id: String { mountPoint }
    public var name: String
    public var mountPoint: String
    public var total: UInt64
    public var available: UInt64
    public var isInternal: Bool

    public var usage: Double { total == 0 ? 0 : Double(total - min(available, total)) / Double(total) }

    public init(name: String, mountPoint: String, total: UInt64, available: UInt64, isInternal: Bool) {
        self.name = name
        self.mountPoint = mountPoint
        self.total = total
        self.available = available
        self.isInternal = isInternal
    }
}

public struct BatteryStats: Codable, Sendable, Equatable {
    /// Charge, 0...1.
    public var level: Double
    public var isCharging: Bool
    public var isPluggedIn: Bool
    /// Minutes to empty (on battery) or to full (charging), when macOS knows.
    public var minutesRemaining: Int?

    public init(level: Double, isCharging: Bool, isPluggedIn: Bool, minutesRemaining: Int?) {
        self.level = level
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
        self.minutesRemaining = minutesRemaining
    }
}

public enum ThermalLevel: String, Codable, Sendable {
    case nominal, fair, serious, critical
}
