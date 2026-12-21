#if os(macOS)
import AppKit
import PadDeckKit
import SwiftUI

/// The menu-bar app's "Customize Screens" window: pages on the left, the selected page in the middle, settings on
/// the right.
public struct ScreenEditor: View {
    @StateObject private var model: ScreenEditorModel
    private let allowsShellCommands: Bool

    /// `calendars` gives the calendars a Calendar widget can show.
    public init(storage: ScreenStorage, allowsShellCommands: Bool, calendars: CalendarProvider? = nil) {
        _model = StateObject(wrappedValue: ScreenEditorModel(storage: storage, allowsShellCommands: allowsShellCommands,
                                                             calendars: calendars))
        self.allowsShellCommands = allowsShellCommands
    }

    public var body: some View {
        ScreenEditorView(model: model)
            .onChange(of: allowsShellCommands) { model.allowsShellCommands = $0 }
    }
}

struct ScreenEditorView: View {
    @ObservedObject var model: ScreenEditorModel
    @State private var confirmingReset = false
    @State private var pageToDelete: PanelPage?

    var body: some View {
        NavigationSplitView {
            PageList(model: model, pageToDelete: $pageToDelete)
                .navigationSplitViewColumnWidth(min: 160, ideal: 180, max: 240)
        } detail: {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    banners
                    ScreenCanvas(model: model)
                }
                .frame(minWidth: 420)
                Divider()
                Inspector(model: model, pageToDelete: $pageToDelete)
                    .frame(width: 310)
            }
        }
        .navigationTitle("Customize Screens")
        .navigationSubtitle(model.isCustom ? "Your screens · iPads update right away" : "Built-in screens")
        .toolbar { toolbar }
        .confirmationDialog("Go back to the built-in screens?", isPresented: $confirmingReset) {
            Button("Use Built-in Screens", role: .destructive) { model.resetToBuiltIn() }
        } message: {
            Text("Your iPads show PadDeck's built-in pages again. Undo brings yours back while this window is open.")
        }
        .confirmationDialog("Delete “\(pageToDelete?.name ?? "")”?", isPresented: Binding(
            get: { pageToDelete != nil }, set: { if !$0 { pageToDelete = nil } })) {
            Button("Delete Page", role: .destructive) {
                if let page = pageToDelete { model.removePage(page.id) }
                pageToDelete = nil
            }
        } message: {
            Text(pageToDelete.map { "Its \($0.widgets.count) widgets go with it." } ?? "")
        }
        .onDisappear { model.saveNow() }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Orientation", selection: $model.orientation) {
                Label("Landscape", systemImage: "rectangle").tag(PanelOrientation.landscape)
                Label("Portrait", systemImage: "rectangle.portrait").tag(PanelOrientation.portrait)
            }
            .pickerStyle(.segmented)
            .labelStyle(.titleAndIcon)
            .help("Every widget has a spot in landscape and one in portrait.")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!model.canUndo)
                .help("Undo")
            Button { model.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!model.canRedo)
                .help("Redo")
            Menu {
                ForEach(["Today", "Mac", "Media", "AI", "Deck"], id: \.self) { group in
                    Section(group) {
                        ForEach(PanelWidgetKind.all.filter { $0.group == group }) { kind in
                            Button { model.addWidget(kind) } label: { Label(kind.name, systemImage: kind.symbol) }
                        }
                    }
                }
            } label: {
                Label("Add Widget", systemImage: "plus")
            }
            .help("Add a widget to this page")
            Menu {
                Button("Use Built-in Screens…") { confirmingReset = true }
                    .disabled(!model.isCustom)
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
        }
    }

    @ViewBuilder private var banners: some View {
        if let problem = model.problem {
            Banner(text: problem + " Your next change replaces it.", symbol: "exclamationmark.triangle.fill",
                   color: .orange)
        }
        if let error = model.saveError {
            Banner(text: error, symbol: "xmark.octagon.fill", color: .red)
        }
        if let notice = model.notice {
            Banner(text: notice, symbol: "info.circle.fill", color: .accentColor) { model.notice = nil }
                .task(id: notice) {
                    try? await Task.sleep(nanoseconds: 6_000_000_000)
                    if model.notice == notice { model.notice = nil }
                }
        }
    }
}

struct PageList: View {
    @ObservedObject var model: ScreenEditorModel
    @Binding var pageToDelete: PanelPage?

    var body: some View {
        List(selection: $model.pageID) {
            Section("Pages") {
                ForEach(model.layout.pages) { page in
                    HStack {
                        Label(page.name.isEmpty ? "Untitled" : page.name, systemImage: "rectangle.grid.2x2")
                        Spacer()
                        Text("\(page.widgets.count)").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .contextMenu {
                        Button("Duplicate") { model.duplicatePage(page.id) }
                            .disabled(model.layout.pages.count >= PanelLayout.maximumPages)
                        Button("Delete…", role: .destructive) { ask(page) }
                            .disabled(model.layout.pages.count <= 1)
                    }
                }
                .onMove { model.movePages(from: $0, to: $1) }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 2) {
                Button { model.addPage() } label: { Image(systemName: "plus").frame(width: 22, height: 18) }
                    .help("Add a page")
                    .disabled(model.layout.pages.count >= PanelLayout.maximumPages)
                Button { if let page = model.page { ask(page) } } label: {
                    Image(systemName: "minus").frame(width: 22, height: 18)
                }
                .help("Delete this page")
                .disabled(model.layout.pages.count <= 1)
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
    }

    /// Deletes an empty page right away; asks first when it has widgets.
    private func ask(_ page: PanelPage) {
        if page.widgets.isEmpty { model.removePage(page.id) } else { pageToDelete = page }
    }
}

struct Banner: View {
    let text: String
    let symbol: String
    let color: Color
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let dismiss {
                Button(action: dismiss) { Image(systemName: "xmark") }.buttonStyle(.borderless).help("Dismiss")
            }
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(color.opacity(0.14))
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
#endif
