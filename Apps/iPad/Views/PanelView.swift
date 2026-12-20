import PadDeckKit
import SwiftUI

/// Where each widget of a page goes for a given window size.
///
/// Landscape windows use the 12 × 8 grid, portrait windows the 8 × 12 grid (each page's portrait frames, or an
/// automatic reflow), and narrow windows (Slide Over, small Split View) a scrolling 4-column reflow.
struct Arrangement {
    struct Item: Identifiable {
        let widget: WidgetInstance
        let rect: CGRect
        var id: UUID { widget.id }
    }

    let items: [Item]
    let contentHeight: CGFloat

    init(page: DeckPage, size: CGSize, spacing: CGFloat) {
        let frames: [(WidgetInstance, GridRect)]
        let columns: Int
        let cellHeight: CGFloat
        if size.width < 560 {
            columns = 4
            frames = Self.reflow(page.widgets, columns: columns)
            cellHeight = (size.width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        } else if size.width >= size.height {
            columns = PanelLayout.columns
            frames = page.widgets.map { ($0, $0.frame) }
            cellHeight = Self.cell(size.height, count: PanelLayout.rows, spacing: spacing)
        } else {
            columns = PanelLayout.rows
            if page.widgets.allSatisfy({ $0.portrait != nil }) {
                frames = page.widgets.map { ($0, $0.portrait!) }
            } else {
                frames = Self.reflow(page.widgets, columns: columns)
            }
            cellHeight = Self.cell(size.height, count: PanelLayout.columns, spacing: spacing)
        }
        let cellWidth = Self.cell(size.width, count: columns, spacing: spacing)
        let height = max(cellHeight, 56)

        items = frames.map { widget, frame in
            Item(widget: widget, rect: CGRect(
                x: CGFloat(frame.x) * (cellWidth + spacing),
                y: CGFloat(frame.y) * (height + spacing),
                width: CGFloat(frame.w) * cellWidth + CGFloat(frame.w - 1) * spacing,
                height: CGFloat(frame.h) * height + CGFloat(frame.h - 1) * spacing))
        }
        contentHeight = items.map(\.rect.maxY).max() ?? 0
    }

    private static func cell(_ length: CGFloat, count: Int, spacing: CGFloat) -> CGFloat {
        max(1, (length - spacing * CGFloat(count - 1)) / CGFloat(count))
    }

    /// Packs widgets in reading order into `columns`, each in the first free spot, then widens widgets into
    /// columns left empty beside them.
    static func reflow(_ widgets: [WidgetInstance], columns: Int) -> [(WidgetInstance, GridRect)] {
        var taken: [[Bool]] = []
        func isFree(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> Bool {
            for row in y..<(y + h) where row < taken.count {
                for column in x..<(x + w) where taken[row][column] { return false }
            }
            return true
        }
        func mark(_ rect: GridRect) {
            while taken.count < rect.y + rect.h { taken.append(Array(repeating: false, count: columns)) }
            for row in rect.y..<(rect.y + rect.h) {
                for column in rect.x..<(rect.x + rect.w) { taken[row][column] = true }
            }
        }

        let ordered = widgets.sorted { ($0.frame.y, $0.frame.x) < ($1.frame.y, $1.frame.x) }
        var placed: [(WidgetInstance, GridRect)] = []
        for widget in ordered {
            let w = min(widget.frame.w, columns)
            let h = widget.frame.h
            var y = 0
            var spot: GridRect?
            while spot == nil {
                for x in 0...(columns - w) where isFree(x, y, w, h) {
                    spot = GridRect(x: x, y: y, w: w, h: h)
                    break
                }
                y += 1
            }
            mark(spot!)
            placed.append((widget, spot!))
        }
        // Widen into empty columns on the right.
        for index in placed.indices {
            var rect = placed[index].1
            while rect.x + rect.w < columns,
                  (rect.y..<(rect.y + rect.h)).allSatisfy({ !taken[$0][rect.x + rect.w] }) {
                for row in rect.y..<(rect.y + rect.h) { taken[row][rect.x + rect.w] = true }
                rect.w += 1
            }
            placed[index].1 = rect
        }
        return placed
    }
}

struct PanelView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 14) {
            TopBar(showSettings: $showSettings)
            if let page = model.currentPage {
                PageGrid(page: page)
                    .id(page.id)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 16)
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environmentObject(model)
                .environmentObject(model.sessions)
        }
    }
}

struct PageGrid: View {
    let page: DeckPage
    private let spacing: CGFloat = 12

    var body: some View {
        GeometryReader { geometry in
            let arrangement = Arrangement(page: page, size: geometry.size, spacing: spacing)
            let content = ZStack(alignment: .topLeading) {
                ForEach(arrangement.items) { item in
                    WidgetView(widget: item.widget, size: item.rect.size)
                        .frame(width: item.rect.width, height: item.rect.height)
                        .offset(x: item.rect.minX, y: item.rect.minY)
                }
            }
            .frame(width: geometry.size.width, height: arrangement.contentHeight, alignment: .topLeading)

            if arrangement.contentHeight > geometry.size.height + 1 {
                ScrollView(.vertical, showsIndicators: false) { content }
            } else {
                content
            }
        }
    }
}

/// Picks the view for a widget kind.
struct WidgetView: View {
    let widget: WidgetInstance
    let size: CGSize

    var body: some View {
        switch widget.kind {
        case .clock: ClockWidget(size: size)
        case .timer: TimerWidget(minutes: widget.config.timerMinutes ?? 25, size: size)
        case .calendar: CalendarWidget(size: size)
        case .weather: WeatherWidget(size: size)
        case .cpu: CPUWidget(size: size)
        case .memory: MemoryWidget(size: size)
        case .gpu: GPUWidget(size: size)
        case .network: NetworkWidget(size: size)
        case .disks: DisksWidget()
        case .system: SystemSummaryWidget()
        case .nowPlaying: NowPlayingWidget(size: size)
        case .volume: VolumeWidget(size: size)
        case .sessions: SessionsWidget(size: size)
        case .button:
            if let button = widget.config.button {
                DeckButtonWidget(button: button, size: size)
            } else {
                Card { Text("Empty button").foregroundColor(Theme.tertiary) }
            }
        }
    }
}

struct TopBar: View {
    @EnvironmentObject private var model: AppModel
    @Binding var showSettings: Bool

    var body: some View {
        HStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(model.layout.pages) { page in
                        let selected = page.id == model.currentPage?.id
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) { model.currentPageID = page.id }
                        } label: {
                            Text(page.name)
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                                .foregroundColor(selected ? .black : Theme.secondary)
                                .padding(.horizontal, 16)
                                .frame(height: 34)
                                .background(Capsule().fill(selected ? Color.white : Color.white.opacity(0.06)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("page-\(page.name)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            ConnectionBadge()
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(Theme.secondary)
                    .frame(width: 38, height: 34)
                    .background(Capsule().fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
        }
        .frame(height: 34)
    }
}

struct ConnectionBadge: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let (color, text): (Color, String) = switch model.status {
        case .connected: (Theme.good, model.welcome?.agentName ?? model.mac?.name ?? "Connected")
        case .idle, .searching: (Theme.warning, "Looking for \(model.mac?.name ?? "your Mac")…")
        case .connecting: (Theme.warning, "Connecting…")
        case .offline: (Theme.bad, "\(model.mac?.name ?? "Mac") is offline")
        }
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Theme.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("connection")
    }
}
