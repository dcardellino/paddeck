#if os(macOS)
import AppKit
import PadDeckKit
import SwiftUI

/// Sizes for drawing a page like the iPad shows it: its tab bar, then the grid.
struct CanvasGeometry {
    let grid: GridSize
    let cell: CGSize
    let topBar: CGFloat
    let inset: CGFloat
    let screen: CGSize

    init(available: CGSize, orientation: PanelOrientation) {
        grid = orientation.grid
        // Cells on a 13-inch iPad are about square in landscape and a little wider than tall in portrait.
        let aspect: CGFloat = orientation == .landscape ? 1 : 1.15
        let insetRatio: CGFloat = 0.12
        let topBarRatio: CGFloat = 0.55
        let byWidth = available.width / (2 * insetRatio + CGFloat(grid.columns) * aspect)
        let byHeight = available.height / (topBarRatio + 2 * insetRatio + CGFloat(grid.rows))
        let height = max(12, min(byWidth, byHeight))
        cell = CGSize(width: height * aspect, height: height)
        inset = height * insetRatio
        topBar = height * topBarRatio
        screen = CGSize(width: 2 * inset + CGFloat(grid.columns) * cell.width,
                        height: topBar + 2 * inset + CGFloat(grid.rows) * cell.height)
    }

    var gap: CGFloat { cell.height * 0.09 }

    func frame(of rect: GridRect) -> CGRect {
        CGRect(x: inset + CGFloat(rect.x) * cell.width + gap / 2,
               y: topBar + inset + CGFloat(rect.y) * cell.height + gap / 2,
               width: CGFloat(rect.width) * cell.width - gap, height: CGFloat(rect.height) * cell.height - gap)
    }
}

/// The selected page, to arrange by dragging.
struct ScreenCanvas: View {
    @ObservedObject var model: ScreenEditorModel
    @State private var drag: Drag?
    @FocusState private var focused: Bool

    /// A widget being moved or resized: where it started and where it would land.
    struct Drag: Equatable {
        var id: UUID
        var start: GridRect
        var rect: GridRect
        var fits: Bool
    }

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { proxy in
                let geometry = CanvasGeometry(available: proxy.size, orientation: model.orientation)
                screen(geometry)
                    .frame(width: geometry.screen.width, height: geometry.screen.height)
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
            Text("Drag a widget to move it, or its corner to resize it. Arrow keys move the selected widget; ⌫ removes it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .background(Color(nsColor: .underPageBackgroundColor))
        .focusable()
        .focused($focused)
        .modifier(NoFocusRing())
        .onMoveCommand { direction in
            switch direction {
            case .left: model.nudgeSelection(columns: -1, rows: 0)
            case .right: model.nudgeSelection(columns: 1, rows: 0)
            case .up: model.nudgeSelection(columns: 0, rows: -1)
            case .down: model.nudgeSelection(columns: 0, rows: 1)
            @unknown default: break
            }
        }
        .onDeleteCommand { model.removeSelected() }
    }

    private func screen(_ geometry: CanvasGeometry) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: geometry.cell.height * 0.3, style: .continuous)
                .fill(PanelColors.screen)
                .overlay(RoundedRectangle(cornerRadius: geometry.cell.height * 0.3, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.6), lineWidth: max(3, geometry.cell.height * 0.07)))
            tabs(geometry)
            cells(geometry)
                .contentShape(Rectangle())
                .onTapGesture {
                    model.selection = nil
                    focused = true
                }
            if let page = model.page {
                ForEach(page.widgets) { widget in
                    tile(widget, geometry)
                }
            }
        }
        .coordinateSpace(name: "screen")
    }

    /// The panel's tab bar: one tab per page, the current one highlighted. Clicking one shows that page.
    private func tabs(_ geometry: CanvasGeometry) -> some View {
        HStack(spacing: geometry.cell.height * 0.06) {
            ForEach(model.layout.pages) { page in
                Text(page.name.isEmpty ? " " : page.name)
                    .font(.system(size: max(9, geometry.topBar * 0.3), weight: .medium, design: .rounded))
                    .lineLimit(1)
                    .padding(.horizontal, geometry.topBar * 0.32)
                    .padding(.vertical, geometry.topBar * 0.12)
                    .foregroundStyle(page.id == model.page?.id ? Color.white : Color.white.opacity(0.55))
                    .background(Capsule().fill(page.id == model.page?.id ? Color.white.opacity(0.16) : .clear))
                    .contentShape(Capsule())
                    .onTapGesture { model.pageID = page.id }
            }
        }
        .padding(geometry.topBar * 0.08)
        .background(Capsule().fill(PanelColors.topBar))
        .frame(width: geometry.screen.width, height: geometry.topBar + geometry.inset)
        .padding(.top, geometry.inset * 0.6)
    }

    private func cells(_ geometry: CanvasGeometry) -> some View {
        Canvas { context, _ in
            for column in 0..<geometry.grid.columns {
                for row in 0..<geometry.grid.rows {
                    let rect = geometry.frame(of: GridRect(x: column, y: row, width: 1, height: 1))
                    context.fill(Path(roundedRect: rect, cornerRadius: geometry.cell.height * 0.12),
                                 with: .color(.white.opacity(0.035)))
                }
            }
        }
        .frame(width: geometry.screen.width, height: geometry.screen.height)
    }

    private func tile(_ widget: PanelWidget, _ geometry: CanvasGeometry) -> some View {
        let dragging = drag?.id == widget.id ? drag : nil
        let rect = dragging?.rect ?? widget.rect(in: model.orientation)
        let frame = geometry.frame(of: rect)
        let selected = model.selection == widget.id
        return TileView(widget: widget, rect: rect, scale: geometry.cell.height)
            .frame(width: frame.width, height: frame.height)
            .overlay(
                RoundedRectangle(cornerRadius: TileView.radius(geometry.cell.height), style: .continuous)
                    .strokeBorder(dragging.map { $0.fits ? Color.accentColor : Color.red } ?? (selected ? .accentColor : .clear),
                                  lineWidth: 2.5))
            .overlay(dragging?.fits == false
                ? RoundedRectangle(cornerRadius: TileView.radius(geometry.cell.height), style: .continuous)
                    .fill(Color.red.opacity(0.25)) : nil)
            .overlay(alignment: .bottomTrailing) {
                if selected {
                    Circle()
                        .fill(Color.white)
                        .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2.5))
                        .frame(width: 15, height: 15)
                        .offset(x: 5, y: 5)
                        .gesture(resizeGesture(widget, geometry))
                        .help("Drag to resize")
                }
            }
            .shadow(color: .black.opacity(dragging == nil ? 0 : 0.5), radius: 10, y: 4)
            .contentShape(Rectangle())
            .onTapGesture {
                model.selection = widget.id
                focused = true
            }
            .gesture(moveGesture(widget, geometry))
            .position(x: frame.midX, y: frame.midY)
            .zIndex(dragging != nil ? 2 : selected ? 1 : 0)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(widget.displayName)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func moveGesture(_ widget: PanelWidget, _ geometry: CanvasGeometry) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("screen"))
            .onChanged { value in
                let start = drag?.id == widget.id ? drag?.start ?? widget.rect(in: model.orientation)
                    : widget.rect(in: model.orientation)
                if drag?.id != widget.id {
                    model.selection = widget.id
                    focused = true
                }
                var rect = start
                rect.x = clamp(start.x + Int((value.translation.width / geometry.cell.width).rounded()),
                               0, geometry.grid.columns - start.width)
                rect.y = clamp(start.y + Int((value.translation.height / geometry.cell.height).rounded()),
                               0, geometry.grid.rows - start.height)
                drag = Drag(id: widget.id, start: start, rect: rect, fits: model.canPlace(rect, widget: widget.id))
            }
            .onEnded { _ in finishDrag() }
    }

    private func resizeGesture(_ widget: PanelWidget, _ geometry: CanvasGeometry) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("screen"))
            .onChanged { value in
                let start = drag?.id == widget.id ? drag?.start ?? widget.rect(in: model.orientation)
                    : widget.rect(in: model.orientation)
                let minimum = widget.info?.minimum ?? GridSize(columns: 1, rows: 1)
                var rect = start
                rect.width = clamp(start.width + Int((value.translation.width / geometry.cell.width).rounded()),
                                   min(minimum.columns, start.width), geometry.grid.columns - start.x)
                rect.height = clamp(start.height + Int((value.translation.height / geometry.cell.height).rounded()),
                                    min(minimum.rows, start.height), geometry.grid.rows - start.y)
                drag = Drag(id: widget.id, start: start, rect: rect, fits: model.canPlace(rect, widget: widget.id))
            }
            .onEnded { _ in finishDrag() }
    }

    private func finishDrag() {
        if let drag, drag.fits, drag.rect != drag.start { model.place(drag.id, at: drag.rect) }
        drag = nil
    }

    private func clamp(_ value: Int, _ low: Int, _ high: Int) -> Int { min(max(value, low), max(low, high)) }
}

/// A widget as the editor draws it: buttons in their color with icon and title, other widgets as a card with
/// their name, like the panel's.
struct TileView: View {
    let widget: PanelWidget
    /// Its spot in the orientation shown.
    let rect: GridRect
    let scale: CGFloat

    static func radius(_ scale: CGFloat) -> CGFloat { min(16, scale * 0.17) }

    var body: some View {
        ZStack {
            if let button = widget.button {
                RoundedRectangle(cornerRadius: Self.radius(scale), style: .continuous)
                    .fill(LinearGradient(colors: [PanelColors.button(button.color),
                                                  PanelColors.button(button.color).opacity(0.78)],
                                         startPoint: .top, endPoint: .bottom))
                VStack(spacing: scale * 0.08) {
                    Symbol(name: button.icon)
                        .font(.system(size: scale * 0.3, weight: .semibold))
                    if !button.title.isEmpty {
                        Text(button.title)
                            .font(.system(size: max(8, scale * 0.14), weight: .semibold, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                }
                .foregroundStyle(Color.white)
                .padding(scale * 0.08)
            } else {
                RoundedRectangle(cornerRadius: Self.radius(scale), style: .continuous)
                    .fill(PanelColors.card)
                    .overlay(RoundedRectangle(cornerRadius: Self.radius(scale), style: .continuous)
                        .strokeBorder(Color.white.opacity(0.07)))
                if rect.width > 1, rect.height > 1 {
                    Symbol(name: widget.info?.symbol ?? "questionmark.square.dashed")
                        .font(.system(size: scale * 0.55, weight: .light))
                        .foregroundStyle((PanelColors.accent(for: widget.kind) ?? .white).opacity(0.25))
                }
                VStack(alignment: .leading) {
                    HStack(spacing: scale * 0.05) {
                        Symbol(name: widget.info?.symbol ?? "questionmark.square.dashed")
                        Text(widget.displayName).lineLimit(1)
                        if widget.kind == "timer", let minutes = widget.timerMinutes {
                            Text("\(minutes) min").foregroundStyle(Color.white.opacity(0.5))
                        }
                    }
                    .font(.system(size: max(8, scale * 0.13), weight: .semibold, design: .rounded))
                    .foregroundStyle(PanelColors.accent(for: widget.kind) ?? Color.white.opacity(0.75))
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(scale * 0.12)
            }
        }
    }
}

/// A focused canvas shows no ring on macOS 14 and later; macOS 13 can't hide it.
struct NoFocusRing: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.focusEffectDisabled()
        } else {
            content
        }
    }
}
#endif
