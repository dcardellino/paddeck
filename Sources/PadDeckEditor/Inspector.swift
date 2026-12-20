#if os(macOS)
import AppKit
import PadDeckKit
import SwiftUI

/// The settings of the selected widget, or of the page when none is selected.
struct Inspector: View {
    @ObservedObject var model: ScreenEditorModel
    @Binding var pageToDelete: PanelPage?

    var body: some View {
        Group {
            if let widget = model.selectedWidget {
                WidgetInspector(model: model, widget: widget)
                    .id(widget.id)
            } else if let page = model.page {
                PageInspector(model: model, page: page, pageToDelete: $pageToDelete)
                    .id(page.id)
            }
        }
        .formStyle(.grouped)
    }
}

struct PageInspector: View {
    @ObservedObject var model: ScreenEditorModel
    let page: PanelPage
    @Binding var pageToDelete: PanelPage?

    var body: some View {
        Form {
            Section("Page") {
                TextField("Name", text: Binding(get: { model.page?.name ?? "" },
                                                set: { model.renamePage(page.id, to: $0) }))
                LabeledContent("Widgets", value: "\(page.widgets.count)")
            }
            Section {
                Button("Duplicate Page") { model.duplicatePage(page.id) }
                    .disabled(model.layout.pages.count >= PanelLayout.maximumPages)
                Button("Delete Page…", role: .destructive) { pageToDelete = page }
                    .foregroundStyle(.red)
                    .disabled(model.layout.pages.count <= 1)
            }
            Section("Arranging") {
                Text("Add widgets with + in the toolbar. Drag a widget to move it, or its corner to resize it.")
                Text("Every widget has a spot in landscape and one in portrait. Switch between them at the top to "
                    + "arrange both.")
                Text("Your iPads show each change right away.")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }
}

struct WidgetInspector: View {
    @ObservedObject var model: ScreenEditorModel
    let widget: PanelWidget

    var body: some View {
        Form {
            Section {
                Label {
                    Text(widget.info?.name ?? widget.kind).font(.headline)
                } icon: {
                    Symbol(name: widget.info?.symbol ?? "questionmark.square.dashed")
                        .foregroundStyle(PanelColors.accent(for: widget.kind) ?? .primary)
                }
                LabeledContent("Landscape", value: describe(widget.frame))
                LabeledContent("Portrait", value: describe(widget.portrait))
            }
            if widget.button != nil {
                ButtonEditor(model: model, id: widget.id)
            }
            if widget.kind == "timer" {
                Section("Timer") {
                    Stepper(value: binding("minutes", \.timerMinutes, default: 25), in: 1...180) {
                        LabeledContent("Starts at", value: "\(widget.timerMinutes ?? 25) min")
                    }
                }
            }
            Section {
                Button("Duplicate") { model.duplicateSelected() }
                Menu("Move to Page") {
                    ForEach(model.layout.pages.filter { $0.id != model.page?.id }) { page in
                        Button(page.name.isEmpty ? "Untitled" : page.name) { model.moveSelected(toPage: page.id) }
                    }
                }
                .disabled(model.layout.pages.count < 2)
                Button("Remove", role: .destructive) { model.removeSelected() }
                    .foregroundStyle(.red)
            }
        }
    }

    private func describe(_ rect: GridRect) -> String {
        "column \(rect.x + 1), row \(rect.y + 1) · \(rect.width) × \(rect.height)"
    }

    private func binding<Value>(_ key: String, _ path: WritableKeyPath<PanelWidget, Value?>,
                                default fallback: Value) -> Binding<Value> {
        let id = widget.id
        return Binding(get: { model.widget(id)?[keyPath: path] ?? fallback },
                       set: { value in model.updateWidget(id, key: key) { $0[keyPath: path] = value } })
    }
}

/// Title, icon, color and action of a button.
struct ButtonEditor: View {
    @ObservedObject var model: ScreenEditorModel
    let id: UUID

    private var button: PanelButton { model.widget(id)?.button ?? .new }

    var body: some View {
        Section("Appearance") {
            TextField("Title", text: field("title", \.title))
            LabeledContent("Icon") { IconPicker(selection: field("icon", \.icon)) }
            LabeledContent("Color") { TintPicker(selection: field("color", \.color)) }
        }
        Section("When pressed") {
            Picker("Action", selection: Binding(get: { ActionKind(button.action) }, set: { kind in
                guard kind != ActionKind(button.action) else { return }
                update { $0.action = kind.example }
            })) {
                ForEach(ActionKind.allCases) { kind in Text(kind.title).tag(kind) }
            }
            ActionEditor(action: field("action", \.action), allowsShellCommands: model.allowsShellCommands) { app in
                // A title that named the old app follows the new one.
                let old = Apps.info(button.action.bundleID ?? "")?.name
                if button.title.isEmpty || button.title == old { update { $0.title = app } }
            }
        }
    }

    private func update(key: String? = nil, _ edit: @escaping (inout PanelButton) -> Void) {
        model.updateWidget(id, key: key) { widget in
            if var button = widget.button {
                edit(&button)
                widget.button = button
            }
        }
    }

    private func field<Value>(_ key: String, _ path: WritableKeyPath<PanelButton, Value>) -> Binding<Value> {
        Binding(get: { button[keyPath: path] }, set: { value in update(key: key) { $0[keyPath: path] = value } })
    }
}

/// The kinds of actions a button can have, for the picker.
enum ActionKind: String, CaseIterable, Identifiable {
    case openApp, openURL, runShortcut, keystroke, media, volume, microphone, system, shell

    var id: String { rawValue }

    init(_ action: DeckAction) {
        switch action {
        case .openApp: self = .openApp
        case .openURL: self = .openURL
        case .runShortcut: self = .runShortcut
        case .keystroke: self = .keystroke
        case .media: self = .media
        case .volume: self = .volume
        case .toggleMicMute: self = .microphone
        case .system: self = .system
        case .shell: self = .shell
        }
    }

    var title: String {
        switch self {
        case .openApp: "Open App"
        case .openURL: "Open Website"
        case .runShortcut: "Run Shortcut"
        case .keystroke: "Press Keys"
        case .media: "Media"
        case .volume: "Volume"
        case .microphone: "Mute Microphone"
        case .system: "Lock or Sleep"
        case .shell: "Shell Command"
        }
    }

    /// What a button does right after switching to this kind.
    var example: DeckAction {
        switch self {
        case .openApp: .openApp(bundleID: "com.apple.finder")
        case .openURL: .openURL(url: "https://")
        case .runShortcut: .runShortcut(name: "")
        case .keystroke: .keystroke(combo: KeyCombo(key: "escape"))
        case .media: .media(command: .playPause)
        case .volume: .volume(command: .toggleMute)
        case .microphone: .toggleMicMute
        case .system: .system(command: .lockScreen)
        case .shell: .shell(command: "")
        }
    }
}

extension DeckAction {
    var bundleID: String? {
        if case .openApp(let bundleID) = self { return bundleID }
        return nil
    }
}

/// The details of one action.
struct ActionEditor: View {
    @Binding var action: DeckAction
    let allowsShellCommands: Bool
    /// Called with an app's name after it's chosen.
    let choseApp: (String) -> Void
    @State private var shortcuts: [String]?

    var body: some View {
        switch action {
        case .openApp(let bundleID):
            AppField(bundleID: bundleID) { action = .openApp(bundleID: $0) } chose: { choseApp($0) }
        case .openURL(let url):
            TextField("Address", text: Binding(get: { url }, set: { action = .openURL(url: $0) }),
                      prompt: Text("https://example.com"))
            if URL(string: url)?.scheme == nil || url.hasSuffix("://") {
                Note("Enter an address with its scheme, such as https://.")
            }
        case .runShortcut(let name):
            if let shortcuts, !shortcuts.isEmpty {
                Picker("Shortcut", selection: Binding(get: { name }, set: { action = .runShortcut(name: $0) })) {
                    if !shortcuts.contains(name) { Text(name.isEmpty ? "Choose…" : name).tag(name) }
                    ForEach(shortcuts, id: \.self) { Text($0).tag($0) }
                }
            } else {
                TextField("Shortcut", text: Binding(get: { name }, set: { action = .runShortcut(name: $0) }),
                          prompt: Text("Name in the Shortcuts app"))
            }
            Text("").frame(height: 0).task { if shortcuts == nil { shortcuts = await ShortcutsList.load() } }
        case .keystroke(let combo):
            KeyComboEditor(combo: Binding(get: { combo }, set: { action = .keystroke(combo: $0) }))
        case .media(let command):
            Picker("Command", selection: Binding(get: { command }, set: { action = .media(command: $0) })) {
                Text("Play/Pause").tag(MediaCommand.playPause)
                Text("Next Track").tag(MediaCommand.next)
                Text("Previous Track").tag(MediaCommand.previous)
            }
        case .volume(let command):
            VolumeEditor(command: Binding(get: { command }, set: { action = .volume(command: $0) }))
        case .toggleMicMute:
            Note("Mutes the Mac's microphone, or turns it back on.")
        case .system(let command):
            Picker("Command", selection: Binding(get: { command }, set: { action = .system(command: $0) })) {
                Text("Lock Screen").tag(SystemCommand.lockScreen)
                Text("Turn Display Off").tag(SystemCommand.sleepDisplay)
            }
        case .shell(let command):
            TextField("Command", text: Binding(get: { command }, set: { action = .shell(command: $0) }),
                      prompt: Text("open ~/Downloads"))
                .font(.system(.body, design: .monospaced))
            if !allowsShellCommands {
                Note("Shell-command buttons are off. Turn on “Allow shell-command buttons” in PadDeck's menu.")
            }
        }
    }
}

struct AppField: View {
    let bundleID: String
    let set: (String) -> Void
    let chose: (String) -> Void

    var body: some View {
        let info = Apps.info(bundleID)
        LabeledContent("App") {
            HStack(spacing: 8) {
                if let info {
                    Image(nsImage: info.icon).resizable().frame(width: 20, height: 20)
                    Text(info.name)
                } else {
                    Text(bundleID.isEmpty ? "None" : "Not on this Mac").foregroundStyle(.secondary)
                }
                Button("Choose…") {
                    if let app = Apps.choose() {
                        set(app.bundleID)
                        chose(app.name)
                    }
                }
            }
        }
        TextField("Bundle ID", text: Binding(get: { bundleID }, set: { set($0.trimmingCharacters(in: .whitespaces)) }))
            .foregroundStyle(.secondary)
    }
}

struct KeyComboEditor: View {
    @Binding var combo: KeyCombo

    var body: some View {
        LabeledContent("Keys") {
            HStack(spacing: 8) {
                Text(KeyNames.display(combo))
                    .font(.system(.title3, design: .rounded).weight(.medium))
                    .frame(minWidth: 70)
                    .padding(.vertical, 3)
                    .padding(.horizontal, 8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.07)))
                KeyRecorder(combo: $combo)
            }
        }
        HStack {
            ForEach(KeyNames.modifierOrder, id: \.self) { modifier in
                Toggle(modifier.symbol, isOn: Binding(get: { combo.modifiers.contains(modifier) }, set: { on in
                    var modifiers = combo.modifiers.filter { $0 != modifier }
                    if on { modifiers.append(modifier) }
                    combo.modifiers = KeyNames.modifierOrder.filter(modifiers.contains)
                }))
                .toggleStyle(.button)
            }
            TextField("Key", text: Binding(get: { combo.key }, set: { combo.key = $0.lowercased() }),
                      prompt: Text("a, space, f5"))
        }
        if !KeyNames.isValid(combo.key) {
            Note("Use one character, or a key name such as return, escape, space, tab, delete, up or f5.")
        }
        Note("macOS keeps some shortcuts, such as ⌘Space, before PadDeck sees them. Set those with the buttons "
            + "and the key's name.")
    }
}

struct VolumeEditor: View {
    @Binding var command: VolumeCommand

    private enum Choice: Hashable { case up, down, mute, set }

    var body: some View {
        Picker("Command", selection: Binding<Choice>(get: {
            switch command {
            case .up: .up
            case .down: .down
            case .toggleMute: .mute
            case .set: .set
            }
        }, set: { choice in
            switch choice {
            case .up: command = .up
            case .down: command = .down
            case .mute: command = .toggleMute
            case .set: if case .set = command {} else { command = .set(level: 0.5) }
            }
        })) {
            Text("Louder").tag(Choice.up)
            Text("Quieter").tag(Choice.down)
            Text("Mute or Unmute").tag(Choice.mute)
            Text("Set Level").tag(Choice.set)
        }
        if case .set(let level) = command {
            Slider(value: Binding(get: { level }, set: { command = .set(level: ($0 * 20).rounded() / 20) }), in: 0...1) {
                Text("\(Int((level * 100).rounded())) %")
            }
        }
    }
}

/// The icons the panel can draw, in a grid.
struct IconPicker: View {
    @Binding var selection: String
    @State private var open = false

    var body: some View {
        Button {
            open.toggle()
        } label: {
            Symbol(name: selection).frame(width: 22)
        }
        .popover(isPresented: $open, arrowEdge: .leading) {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 6), count: 8), spacing: 6) {
                    ForEach(PanelButton.icons, id: \.self) { name in
                        Button {
                            selection = name
                            open = false
                        } label: {
                            Symbol(name: name)
                                .font(.system(size: 16))
                                .frame(width: 34, height: 34)
                                .background(RoundedRectangle(cornerRadius: 7)
                                    .fill(name == selection ? Color.accentColor.opacity(0.3) : Color.primary.opacity(0.05)))
                        }
                        .buttonStyle(.plain)
                        .help(name)
                    }
                }
                .padding(12)
            }
            .frame(width: 340, height: 300)
        }
    }
}

/// The panel's button colors.
struct TintPicker: View {
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 5) {
            ForEach(PanelButton.colors, id: \.name) { color in
                Circle()
                    .fill(Color(hex: color.hex))
                    .frame(width: 17, height: 17)
                    .overlay(Circle().strokeBorder(Color.primary, lineWidth: color.name == selection ? 2 : 0).padding(-3))
                    .padding(3)
                    .contentShape(Circle())
                    .onTapGesture { selection = color.name }
                    .help(color.name.capitalized)
                    .accessibilityLabel(color.name.capitalized)
                    .accessibilityAddTraits(color.name == selection ? [.isButton, .isSelected] : .isButton)
            }
        }
    }
}

struct Note: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
#endif
