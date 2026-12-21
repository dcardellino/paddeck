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
            if widget.kind == "calendar" {
                CalendarPicker(model: model, id: widget.id)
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

/// Which calendars a Calendar widget shows: all of them, or the ones ticked.
struct CalendarPicker: View {
    @ObservedObject var model: ScreenEditorModel
    let id: UUID
    @State private var asking = false

    private var chosen: [String]? { model.widget(id)?.calendars }
    /// Whether there's a calendar to tick.
    private var canChoose: Bool { model.calendarChoices?.calendars.isEmpty == false }

    var body: some View {
        Section("Calendars") {
            Picker("Show", selection: Binding(get: { chosen == nil },
                                              set: { model.setShowsAllCalendars($0, widget: id) })) {
                Text("All calendars").tag(true)
                Text("Only the ones ticked").tag(false)
            }
            .pickerStyle(.radioGroup)
            // Choosing starts from the list, so it waits for calendars to choose from.
            .disabled(chosen == nil && !canChoose)
            if chosen == nil {
                Note("All of this Mac’s calendars, and the Google calendars ticked in Google Calendar.")
            } else if chosen?.isEmpty == true {
                Note(canChoose ? "Tick at least one calendar, or the widget stays empty."
                    : "There’s no calendar to tick yet, so the widget stays empty. Allow PadDeck to read your "
                        + "calendars below, or show all calendars.")
            }
        }
        .task(id: id) { await model.refreshCalendarChoices() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            // Back from macOS's prompt, System Settings or the Google window: list them again while some are missing.
            if let choices = model.calendarChoices, Self.isIncomplete(choices) {
                Task { await model.refreshCalendarChoices() }
            }
        }
        if chosen != nil {
            if let choices = model.calendarChoices {
                ForEach(Array(Self.groups(choices.calendars).enumerated()), id: \.offset) { _, group in
                    Section(group.title) {
                        ForEach(group.calendars) { calendar in
                            Toggle(isOn: Binding(get: { chosen?.contains(calendar.id) == true },
                                                 set: { model.setCalendar(calendar.id, shown: $0, widget: id) })) {
                                HStack(spacing: 7) {
                                    Circle()
                                        .fill(calendar.color.map { Color(hex: $0) } ?? Color.secondary)
                                        .frame(width: 10, height: 10)
                                    Text(calendar.name)
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                }
                let missing = model.missingCalendars(widget: id)
                if !missing.isEmpty {
                    Section {
                        Note(missing.count == 1 ? "One calendar chosen for this widget is gone."
                            : "\(missing.count) calendars chosen for this widget are gone.")
                        Button(missing.count == 1 ? "Forget It" : "Forget Them") {
                            model.forgetMissingCalendars(widget: id)
                        }
                    }
                }
            } else {
                Section {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Looking for calendars…").foregroundStyle(.secondary)
                    }
                }
            }
        }
        let hints = Self.hints(model.calendarChoices)
        if !hints.isEmpty {
            Section {
                ForEach(hints) { hint in
                    Note(hint.text)
                    if let fix = hint.fix {
                        Button(fix.title) { perform(fix) }
                            .disabled(asking)
                    }
                }
            }
        }
    }

    private func perform(_ fix: Fix) {
        switch fix {
        case .allowMac:
            asking = true
            Task {
                await model.requestMacCalendarAccess()
                asking = false
            }
        case .openPrivacySettings:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                NSWorkspace.shared.open(url)
            }
        case .setUpGoogle:
            model.setUpGoogle()
        }
    }

    /// The calendars by account, in the order they come.
    static func groups(_ calendars: [CalendarChoice]) -> [(title: String, calendars: [CalendarChoice])] {
        var groups: [(title: String, calendars: [CalendarChoice])] = []
        for calendar in calendars {
            let title = switch calendar.source {
            case .mac: calendar.account.isEmpty ? "This Mac" : "This Mac · \(calendar.account)"
            case .google: "Google · \(calendar.account)"
            }
            if groups.last?.title == title {
                groups[groups.count - 1].calendars.append(calendar)
            } else {
                groups.append((title, [calendar]))
            }
        }
        return groups
    }

    /// What lets PadDeck list more calendars.
    enum Fix: Equatable {
        case allowMac, openPrivacySettings, setUpGoogle

        var title: String {
            switch self {
            case .allowMac: "Allow Access…"
            case .openPrivacySettings: "Open Privacy Settings…"
            case .setUpGoogle: "Set Up Google…"
            }
        }
    }

    struct Hint: Identifiable, Equatable {
        var text: String
        var fix: Fix?

        var id: String { text }
    }

    /// Why calendars may be missing from the list, and what to do about it.
    static func hints(_ choices: CalendarChoices?) -> [Hint] {
        guard let choices else { return [] }
        var hints: [Hint] = []
        switch choices.macAccess {
        case .notDetermined:
            hints.append(Hint(text: "To show this Mac’s calendars, PadDeck needs your permission. macOS asks you once.",
                              fix: .allowMac))
        case .denied:
            hints.append(Hint(text: "PadDeck isn’t allowed to read this Mac’s calendars. Turn it on in System "
                + "Settings › Privacy & Security › Calendars.", fix: .openPrivacySettings))
        case .granted, .unavailable:
            break
        }
        switch choices.google {
        case .notConnected:
            hints.append(Hint(text: "Connect Google to show Google calendars too.", fix: .setUpGoogle))
        case .unavailable:
            hints.append(Hint(text: "Google’s calendars couldn’t be listed just now"
                + (choices.googleProblem.map { ": \($0)" } ?? "."), fix: nil))
        case .signInAgain, .notAllowed:
            hints.append(Hint(text: choices.googleProblem ?? "Connect Google again to show Google calendars.",
                              fix: .setUpGoogle))
        case .ok, nil:
            break
        }
        return hints
    }

    /// Whether PadDeck might list more calendars later: one of the accounts couldn't be listed.
    static func isIncomplete(_ choices: CalendarChoices) -> Bool {
        choices.macAccess == .notDetermined || choices.macAccess == .denied
            || (choices.google != nil && choices.google != .ok)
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
