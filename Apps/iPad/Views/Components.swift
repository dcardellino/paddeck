import PadDeckKit
import SwiftUI

enum Theme {
    static let background = Color(hex: 0x0A0B0F)
    static let backgroundTop = Color(hex: 0x12141B)
    static let card = Color(hex: 0x16181F)
    static let cardRaised = Color(hex: 0x1D2029)
    static let border = Color.white.opacity(0.07)
    static let secondary = Color.white.opacity(0.58)
    static let tertiary = Color.white.opacity(0.34)

    static let cpu = Color(hex: 0x4FD1FF)
    static let memory = Color(hex: 0xA78BFA)
    static let gpu = Color(hex: 0x34D399)
    static let download = Color(hex: 0x60A5FA)
    static let upload = Color(hex: 0xF472B6)
    static let disk = Color(hex: 0xFBBF24)
    static let ai = Color(hex: 0xF0A06B)
    static let media = Color(hex: 0xF472B6)
    static let good = Color(hex: 0x34D399)
    static let warning = Color(hex: 0xFBBF24)
    static let bad = Color(hex: 0xF87171)

    static func number(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }

    /// Green, then amber, then red as `value` (0...1) rises.
    static func load(_ value: Double) -> Color {
        value < 0.6 ? good : value < 0.85 ? warning : bad
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

extension DeckColor {
    var color: Color {
        switch self {
        case .graphite: Color(hex: 0x3A3F4B)
        case .blue: Color(hex: 0x3B82F6)
        case .teal: Color(hex: 0x14B8A6)
        case .green: Color(hex: 0x22C55E)
        case .yellow: Color(hex: 0xEAB308)
        case .orange: Color(hex: 0xF97316)
        case .red: Color(hex: 0xEF4444)
        case .pink: Color(hex: 0xEC4899)
        case .purple: Color(hex: 0x8B5CF6)
        }
    }
}

/// The rounded tile every widget sits on.
struct Card<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.border))
    }
}

struct WidgetHeader: View {
    let title: String
    let symbol: String
    let tint: Color
    var trailing: String?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(tint)
            Text(title.uppercased())
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .kerning(0.6)
                .foregroundColor(Theme.secondary)
            Spacer(minLength: 4)
            if let trailing {
                Text(trailing)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Theme.tertiary)
                    .lineLimit(1)
            }
        }
    }
}

/// A line chart of recent values, filled underneath.
struct Sparkline: View {
    let values: [Double]
    /// Fixed top of the scale (e.g. 1 for percentages); nil scales to the largest value.
    var maximum: Double?
    let color: Color
    var capacity = 120

    var body: some View {
        GeometryReader { geometry in
            let top = maximum ?? max(values.max() ?? 1, 1)
            let line = path(in: geometry.size, top: top)
            ZStack {
                fill(line, size: geometry.size)
                    .fill(LinearGradient(gradient: Gradient(colors: [color.opacity(0.35), color.opacity(0.02)]),
                                         startPoint: .top, endPoint: .bottom))
                line.stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
    }

    /// Points across the full width: a short history is stretched (to at least 20 points) until it fills the
    /// capacity, then the chart scrolls.
    private var span: Int { max(min(values.count, capacity), 20) }

    private func path(in size: CGSize, top: Double) -> Path {
        var path = Path()
        guard values.count > 1, size.width > 0 else { return path }
        let step = size.width / CGFloat(span - 1)
        let start = size.width - step * CGFloat(values.count - 1)
        for (index, value) in values.enumerated() {
            let point = CGPoint(x: start + step * CGFloat(index),
                                y: size.height - CGFloat(min(value / top, 1)) * (size.height - 2) - 1)
            index == 0 ? path.move(to: point) : path.addLine(to: point)
        }
        return path
    }

    private func fill(_ line: Path, size: CGSize) -> Path {
        var area = line
        guard let last = line.currentPoint, !line.isEmpty else { return area }
        area.addLine(to: CGPoint(x: last.x, y: size.height))
        area.addLine(to: CGPoint(x: size.width - CGFloat(values.count - 1) * size.width / CGFloat(span - 1),
                                 y: size.height))
        area.closeSubpath()
        return area
    }
}

struct RingGauge: View {
    let value: Double
    let color: Color
    var lineWidth: CGFloat = 10

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.08), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: CGFloat(min(max(value, 0), 1)))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.5), value: value)
        }
    }
}

struct BarMeter: View {
    let value: Double
    let color: Color
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule().fill(color)
                    .frame(width: max(height, geometry.size.width * CGFloat(min(max(value, 0), 1))))
                    .animation(.easeOut(duration: 0.4), value: value)
            }
        }
        .frame(height: height)
    }
}

enum Format {
    static func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))"
    }

    static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory)
    }

    static func diskBytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .file)
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        let units = ["B/s", "KB/s", "MB/s", "GB/s"]
        var value = bytesPerSecond
        var unit = 0
        while value >= 1000, unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        let number = String(format: value >= 100 || unit == 0 ? "%.0f" : "%.1f", locale: .current, value)
        return "\(number) \(units[unit])"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = seconds >= 86_400 ? [.day, .hour] : seconds >= 3600 ? [.hour, .minute] : [.minute]
        formatter.maximumUnitCount = 2
        return formatter.string(from: seconds) ?? "–"
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    static func tokens(_ count: Int) -> String {
        count >= 1_000_000 ? String(format: "%.1fM", locale: .current, Double(count) / 1_000_000)
            : count >= 1000 ? String(format: "%.1fk", locale: .current, Double(count) / 1000) : "\(count)"
    }

    static func relative(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min" }
        if seconds < 86_400 { return "\(Int(seconds / 3600)) h" }
        return "\(Int(seconds / 86_400)) d"
    }
}

/// A short message at the bottom of the screen.
struct ToastView: View {
    let toast: Toast

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundColor(toast.isError ? Theme.warning : Theme.good)
            Text(toast.text)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.white)
                .lineLimit(3)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Capsule().fill(Theme.cardRaised))
        .overlay(Capsule().strokeBorder(Theme.border))
        .shadow(color: .black.opacity(0.4), radius: 16, y: 6)
        .padding(.bottom, 24)
        .frame(maxWidth: 640)
    }
}
