import PadDeckKit
import SwiftUI

/// Placeholder while no sample has arrived.
struct WaitingForData: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 6) {
            Spacer()
            Image(systemName: model.isConnected ? "hourglass" : "wifi.slash")
                .font(.system(size: 20, weight: .medium))
                .foregroundColor(Theme.tertiary)
            Text(model.isConnected ? "Waiting for data" : "Not connected")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Theme.tertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

struct CPUWidget: View {
    let size: CGSize
    @EnvironmentObject private var live: LiveStats
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Card {
            if let cpu = live.stats?.cpu {
                let compact = size.height < 200 || size.width < 200
                VStack(alignment: .leading, spacing: 10) {
                    WidgetHeader(title: "CPU", symbol: "cpu", tint: Theme.cpu,
                                 trailing: compact ? nil : model.welcome?.machine.chip)
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(Format.percent(cpu.usage))
                            .font(Theme.number(min(size.height * 0.3, 64)))
                        Text("%").font(Theme.number(22, weight: .medium)).foregroundColor(Theme.secondary)
                        Spacer()
                        if !compact {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("user \(Format.percent(cpu.user)) %")
                                Text("system \(Format.percent(cpu.system)) %")
                            }
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundColor(Theme.secondary)
                        }
                    }
                    Sparkline(values: live.cpu.values, maximum: 1, color: Theme.cpu)
                    if size.height > 320 {
                        CoreBars(cores: cpu.cores)
                            .frame(height: min(70, size.height * 0.18))
                    }
                }
            } else {
                WidgetHeader(title: "CPU", symbol: "cpu", tint: Theme.cpu)
                WaitingForData()
            }
        }
    }
}

struct CoreBars: View {
    let cores: [Double]

    var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(cores.enumerated()), id: \.offset) { _, value in
                GeometryReader { geometry in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Theme.cpu.opacity(0.35 + 0.65 * value))
                            .frame(height: max(3, geometry.size.height * CGFloat(value)))
                    }
                }
                .background(RoundedRectangle(cornerRadius: 2, style: .continuous).fill(Color.white.opacity(0.05)))
            }
        }
    }
}

struct MemoryWidget: View {
    let size: CGSize
    @EnvironmentObject private var live: LiveStats

    var body: some View {
        Card {
            if let memory = live.stats?.memory {
                let pressureColor: Color = switch memory.pressure {
                case .normal: Theme.good
                case .warning: Theme.warning
                case .critical: Theme.bad
                }
                VStack(alignment: .leading, spacing: 8) {
                    WidgetHeader(title: "Memory", symbol: "memorychip", tint: Theme.memory,
                                 trailing: "pressure \(memory.pressure.rawValue)")
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(Format.bytes(memory.used)).font(Theme.number(min(size.height * 0.24, 44)))
                        Text("of \(Format.bytes(memory.total))")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(Theme.secondary)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    if size.height > 260 {
                        SegmentedMemoryBar(memory: memory)
                        Sparkline(values: live.memory.values, maximum: 1, color: Theme.memory)
                        if memory.swapUsed > 0 {
                            Text("Swap \(Format.bytes(memory.swapUsed))")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(Theme.secondary)
                        }
                    } else {
                        BarMeter(value: memory.usage, color: pressureColor)
                        if size.height > 180 {
                            Sparkline(values: live.memory.values, maximum: 1, color: Theme.memory)
                        }
                    }
                }
            } else {
                WidgetHeader(title: "Memory", symbol: "memorychip", tint: Theme.memory)
                WaitingForData()
            }
        }
    }
}

struct SegmentedMemoryBar: View {
    let memory: MemoryStats

    var body: some View {
        let parts: [(String, UInt64, Color)] = [
            ("App", memory.app, Theme.memory),
            ("Wired", memory.wired, Color(hex: 0x7C3AED)),
            ("Compressed", memory.compressed, Color(hex: 0xC4B5FD)),
        ]
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geometry in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.0) { part in
                        Rectangle().fill(part.2)
                            .frame(width: geometry.size.width * CGFloat(Double(part.1) / Double(max(memory.total, 1))))
                    }
                    Spacer(minLength: 0)
                }
                .background(Color.white.opacity(0.08))
                .clipShape(Capsule())
            }
            .frame(height: 10)
            HStack(spacing: 12) {
                ForEach(parts, id: \.0) { part in
                    HStack(spacing: 4) {
                        Circle().fill(part.2).frame(width: 7, height: 7)
                        Text("\(part.0) \(Format.bytes(part.1))")
                    }
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(Theme.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
    }
}

struct GPUWidget: View {
    let size: CGSize
    @EnvironmentObject private var live: LiveStats

    var body: some View {
        Card {
            if let stats = live.stats {
                VStack(alignment: .leading, spacing: 10) {
                    WidgetHeader(title: "GPU", symbol: "square.stack.3d.down.right", tint: Theme.gpu)
                    if let gpu = stats.gpu {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(Format.percent(gpu.usage)).font(Theme.number(min(size.height * 0.28, 56)))
                            Text("%").font(Theme.number(20, weight: .medium)).foregroundColor(Theme.secondary)
                        }
                        Text(gpu.name)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Theme.secondary)
                            .lineLimit(1)
                        Sparkline(values: live.gpu.values, maximum: 1, color: Theme.gpu)
                    } else {
                        Spacer()
                        Text("macOS doesn't report GPU use on this Mac.")
                            .font(.system(size: 13))
                            .foregroundColor(Theme.tertiary)
                        Spacer()
                    }
                }
            } else {
                WidgetHeader(title: "GPU", symbol: "square.stack.3d.down.right", tint: Theme.gpu)
                WaitingForData()
            }
        }
    }
}

struct NetworkWidget: View {
    let size: CGSize
    @EnvironmentObject private var live: LiveStats

    var body: some View {
        Card {
            if let network = live.stats?.network {
                let top = max(live.received.values.max() ?? 0, live.sent.values.max() ?? 0, 10_000)
                VStack(alignment: .leading, spacing: 8) {
                    WidgetHeader(title: "Network", symbol: "arrow.up.arrow.down", tint: Theme.download,
                                 trailing: network.interface)
                    HStack(spacing: 16) {
                        RateLabel(symbol: "arrow.down", value: network.receivedPerSecond, color: Theme.download,
                                  size: min(size.height * 0.16, 30))
                        RateLabel(symbol: "arrow.up", value: network.sentPerSecond, color: Theme.upload,
                                  size: min(size.height * 0.16, 30))
                    }
                    ZStack {
                        Sparkline(values: live.received.values, maximum: top, color: Theme.download)
                        Sparkline(values: live.sent.values, maximum: top, color: Theme.upload)
                    }
                }
            } else {
                WidgetHeader(title: "Network", symbol: "arrow.up.arrow.down", tint: Theme.download)
                WaitingForData()
            }
        }
    }
}

struct RateLabel: View {
    let symbol: String
    let value: Double
    let color: Color
    let size: CGFloat

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: size * 0.6, weight: .bold)).foregroundColor(color)
            Text(Format.rate(value)).font(Theme.number(size)).lineLimit(1).minimumScaleFactor(0.6)
        }
    }
}

struct DisksWidget: View {
    @EnvironmentObject private var live: LiveStats

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                WidgetHeader(title: "Disks", symbol: "internaldrive", tint: Theme.disk)
                if let disks = live.stats?.disks, !disks.isEmpty {
                    ForEach(disks) { disk in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(disk.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                Spacer()
                                Text("\(Format.diskBytes(disk.available)) free")
                                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                                    .foregroundColor(Theme.secondary)
                            }
                            BarMeter(value: disk.usage, color: Theme.load(disk.usage))
                            Text("\(Format.diskBytes(disk.total - min(disk.available, disk.total))) of \(Format.diskBytes(disk.total)) used")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(Theme.tertiary)
                        }
                    }
                    Spacer(minLength: 0)
                } else {
                    WaitingForData()
                }
            }
        }
    }
}

struct SystemSummaryWidget: View {
    @EnvironmentObject private var live: LiveStats
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                WidgetHeader(title: "System", symbol: "desktopcomputer", tint: Theme.cpu)
                if let stats = live.stats {
                    if let machine = model.welcome?.machine {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(machine.chip).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                            Text("\(machine.osVersion) · \(Format.bytes(machine.memory))")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(Theme.secondary)
                                .lineLimit(1)
                        }
                    }
                    if let battery = stats.battery {
                        SummaryRow(symbol: battery.isCharging ? "battery.100.bolt" : "battery.75", label: "Battery",
                                   value: "\(Format.percent(battery.level)) %"
                                       + (battery.minutesRemaining.map { " · \(Format.duration(TimeInterval($0 * 60)))" } ?? ""),
                                   tint: battery.level < 0.2 && !battery.isPluggedIn ? Theme.bad : Theme.good)
                    } else {
                        SummaryRow(symbol: "powerplug", label: "Power", value: "Mains", tint: Theme.good)
                    }
                    SummaryRow(symbol: "thermometer.medium", label: "Thermal", value: stats.thermal.rawValue.capitalized,
                               tint: stats.thermal == .nominal ? Theme.good : stats.thermal == .fair ? Theme.warning : Theme.bad)
                    SummaryRow(symbol: "clock.arrow.circlepath", label: "Uptime", value: Format.duration(stats.uptime),
                               tint: Theme.cpu)
                    if stats.loadAverage.count == 3 {
                        SummaryRow(symbol: "gauge.medium", label: "Load",
                                   value: stats.loadAverage.map { String(format: "%.2f", locale: .current, $0) }.joined(separator: "  "),
                                   tint: Theme.cpu)
                    }
                    Spacer(minLength: 0)
                } else {
                    WaitingForData()
                }
            }
        }
    }
}

struct SummaryRow: View {
    let symbol: String
    let label: String
    let value: String
    let tint: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundColor(tint).frame(width: 22)
            Text(label).foregroundColor(Theme.secondary)
            Spacer()
            Text(value).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.7)
        }
        .font(.system(size: 14).monospacedDigit())
    }
}
