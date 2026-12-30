import AppKit
import MusterCore
import SwiftUI

private typealias Metrics = Theme.AddMenu

private extension ComposerSection {
    var title: String {
        switch self {
        case .skills: "Skills"
        case .apps: "Apps"
        case .recent: "Recent files"
        case .commands: "Commands"
        }
    }

    var symbol: String {
        switch self {
        case .skills: "sparkles"
        case .apps: "puzzlepiece.extension"
        case .recent: "clock"
        case .commands: "command"
        }
    }
}

/// A short first menu, independent of how many skills, apps or files the person has.
public struct PlusMenu: View {
    private enum RootEntry: Hashable {
        case attach
        case section(ComposerSection)

        var title: String {
            switch self {
            case .attach: "Attach files…"
            case let .section(section): section.title
            }
        }

        var symbol: String {
            switch self {
            case .attach: "paperclip"
            case let .section(section): section.symbol
            }
        }

        var hint: String? {
            switch self {
            case .attach: "⌘U"
            case .section(.skills): "⌥⌘S"
            case .section(.commands): "/"
            case .section(.apps), .section(.recent): nil
            }
        }

        var isSubmenu: Bool {
            if case .section = self { true } else { false }
        }
    }

    @Environment(AppModel.self) private var model
    @State private var section: ComposerSection?
    @State private var rootIndex: Int?
    private let startedInSection: Bool
    let place: ComposerPlace
    let choose: (Suggestion) -> Void
    let onImport: () -> Void
    let close: () -> Void

    public init(place: ComposerPlace, section: ComposerSection? = nil,
                choose: @escaping (Suggestion) -> Void = { _ in },
                onImport: @escaping () -> Void = {}, close: @escaping () -> Void = {}) {
        self.place = place
        _section = State(initialValue: section)
        startedInSection = section != nil
        self.choose = choose
        self.onImport = onImport
        self.close = close
    }

    private var rootEntries: [RootEntry] {
        var entries: [RootEntry] = [.attach, .section(.skills)]
        if case .chat = place { entries.append(.section(.apps)) }
        entries.append(.section(.recent))
        if !model.availableSlashCommands(in: place).isEmpty { entries.append(.section(.commands)) }
        return entries
    }

    public var body: some View {
        Group {
            if let section {
                ComposerPicker(
                    section: section,
                    place: place,
                    closeOnEmptyEscape: startedInSection,
                    choose: choose,
                    back: { self.section = nil },
                    close: close
                )
                .id(section)
                .frame(width: Metrics.pickerWidth)
            } else {
                let entries = rootEntries
                VStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element) { offset, entry in
                        AddRow(
                            title: entry.title,
                            symbol: entry.symbol,
                            hint: entry.hint,
                            submenu: entry.isSubmenu,
                            active: rootIndex == offset
                        ) {
                            activate(entry)
                        }
                        .onHover { over in
                            if over { rootIndex = offset }
                            else if rootIndex == offset { rootIndex = nil }
                        }
                        if entry == .attach {
                            Divider().padding(.vertical, Theme.actionGap)
                        }
                    }
                }
                .frame(width: Metrics.width)
                .background(RootMenuKeyMonitor { key in handleRootKey(key, entries: entries) })
                .onExitCommand(perform: close)
            }
        }
        .padding(Metrics.inset)
        .background(Theme.composer, in: RoundedRectangle(cornerRadius: Metrics.panelRadius))
        .overlay {
            RoundedRectangle(cornerRadius: Metrics.panelRadius)
                .strokeBorder(Theme.hairlineStrong, lineWidth: Theme.Conversation.rim)
                .allowsHitTesting(false)
        }
        .shadow(color: Theme.Conversation.fieldShadow, radius: Theme.Conversation.shadowRadius, y: Theme.Conversation.shadowY)
    }

    private func activate(_ entry: RootEntry) {
        switch entry {
        case .attach: onImport()
        case let .section(section): self.section = section
        }
    }

    private func handleRootKey(_ key: RootMenuKeyMonitor.Key, entries: [RootEntry]) -> Bool {
        switch key {
        case .escape:
            close()
            return true
        case .down:
            guard !entries.isEmpty else { return true }
            rootIndex = rootIndex.map { ($0 + 1) % entries.count } ?? 0
            return true
        case .up:
            guard !entries.isEmpty else { return true }
            rootIndex = rootIndex.map { ($0 - 1 + entries.count) % entries.count } ?? (entries.count - 1)
            return true
        case .enter:
            guard let rootIndex, entries.indices.contains(rootIndex) else { return false }
            activate(entries[rootIndex])
            return true
        case .right:
            guard let rootIndex, entries.indices.contains(rootIndex), entries[rootIndex].isSubmenu else { return false }
            activate(entries[rootIndex])
            return true
        }
    }
}

private struct AddRow: View {
    let title: String
    let symbol: String
    var hint: String?
    var submenu = false
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Metrics.gap) {
                Image(systemName: symbol)
                    .font(Theme.Glyph.menuButton)
                    .frame(width: Metrics.icon)
                Text(title)
                    .font(Metrics.title)
                    .foregroundStyle(active ? Color.white : Theme.text)
                Spacer(minLength: Metrics.gap)
                if let hint { Text(hint).font(Theme.rowDetail) }
                if submenu { Image(systemName: "chevron.right").font(Theme.Glyph.menuChevron) }
            }
            .foregroundStyle(active ? Metrics.selectedText : Theme.secondary)
            .padding(.horizontal, Metrics.rowInset)
            .frame(height: Metrics.row)
            .background(Color.accentColor.shown(when: active), in: RoundedRectangle(cornerRadius: Metrics.radius))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .clickable()
    }
}

private struct ComposerPicker: View {
    @Environment(AppModel.self) private var model
    let section: ComposerSection
    let place: ComposerPlace
    let closeOnEmptyEscape: Bool
    let choose: (Suggestion) -> Void
    let back: () -> Void
    let close: () -> Void
    @State private var query = ""
    @State private var index = 0
    @State private var scrollToken = 0
    @State private var searchFocusToken = 0
    @State private var recent: [Suggestion] = []

    var body: some View {
        let items = section == .recent ? recent : model.composerItems(section, in: place)
        let results = Suggestion.matching(items, query: query)
        let selected = Set(model[composer: place].chips.map(\.reference))
        VStack(spacing: Theme.actionGap) {
            HStack(spacing: Metrics.inset) {
                ChromeButton(symbol: "chevron.left", help: "Back", action: back)
                Text(section.title).font(Theme.title)
                Spacer()
                if section == .skills || section == .apps {
                    Button("Manage") {
                        close()
                        let key = section == .skills ? "skills" : "connectors"
                        NotificationCenter.default.post(name: .musterShowLibrary, object: nil, userInfo: ["section": key])
                    }
                    .buttonStyle(TextLinkStyle(color: Theme.secondary))
                    .padding(.trailing, Metrics.rowInset)
                }
            }
            HStack(spacing: Metrics.gap) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondary)
                PickerSearchField(text: $query, focusToken: searchFocusToken) { key in
                    handleSearchKey(key, results: results)
                }
                if !query.isEmpty {
                    Button {
                        query = ""
                        searchFocusToken += 1
                    } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.quiet)
                    .clickable()
                    .help("Clear search")
                }
            }
            .font(Theme.Conversation.detail)
            .padding(.horizontal, Metrics.rowInset)
            .frame(height: Metrics.row)
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: Metrics.radius))
            .padding(.horizontal, Theme.actionGap)

            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if results.isEmpty {
                            Text(query.isEmpty ? "No " + section.title.lowercased() : "No matches")
                                .font(Theme.rowDetail)
                                .foregroundStyle(Theme.secondary)
                                .frame(height: Metrics.result)
                        }
                        ForEach(Array(results.enumerated()), id: \.element.id) { offset, item in
                            PickerRow(item: item, checked: selected.contains(item.reference), active: index == offset) {
                                choose(item)
                            }
                            .id(offset)
                            .onHover { over in if over { index = offset } }
                        }
                    }
                }
                .frame(height: CGFloat(max(1, min(items.count, Metrics.resultLimit))) * Metrics.result)
                .onChange(of: scrollToken) { reader.scrollTo(index) }
                .onChange(of: query) {
                    index = 0
                    reader.scrollTo(0, anchor: .top)
                }
            }
        }
        .onAppear {
            if section == .recent { recent = model.composerItems(.recent, in: place) }
            searchFocusToken += 1
        }
        .onExitCommand {
            if !query.isEmpty { query = "" }
            else if closeOnEmptyEscape { close() }
            else { back() }
        }
    }

    private func handleSearchKey(_ key: PickerSearchField.Key, results: [Suggestion]) -> Bool {
        switch key {
        case .up:
            step(-1, count: results.count)
            return true
        case .down:
            step(1, count: results.count)
            return true
        case .enter, .tab:
            guard results.indices.contains(index) else { return key == .tab }
            choose(results[index])
            return true
        case .escape:
            if !query.isEmpty {
                query = ""
            } else if closeOnEmptyEscape {
                close()
            } else {
                back()
            }
            return true
        }
    }

    private func step(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        index = (index + delta + count) % count
        scrollToken += 1
    }
}

/// AppKit-backed search field inside the floating picker so opening a submenu reliably moves
/// first responder out of the chat's `ComposerTextView` and handles arrow/tab/escape keys directly.
private struct PickerSearchField: NSViewRepresentable {
    enum Key { case up, down, enter, tab, escape }

    @Binding var text: String
    let focusToken: Int
    let onKey: (Key) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.delegate = context.coordinator
        field.placeholderString = "Search"
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Metrics.searchNS
        field.textColor = Theme.textNS
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        context.coordinator.field = field
        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
        }
        if context.coordinator.focusToken != focusToken {
            context.coordinator.focusToken = focusToken
            DispatchQueue.main.async {
                field.window?.makeFirstResponder(field)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PickerSearchField
        weak var field: NSTextField?
        var focusToken: Int

        init(_ parent: PickerSearchField) {
            self.parent = parent
            self.focusToken = parent.focusToken
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): return parent.onKey(.up)
            case #selector(NSResponder.moveDown(_:)): return parent.onKey(.down)
            case #selector(NSResponder.insertNewline(_:)): return parent.onKey(.enter)
            case #selector(NSResponder.insertTab(_:)): return parent.onKey(.tab)
            case #selector(NSResponder.cancelOperation(_:)): return parent.onKey(.escape)
            default: return false
            }
        }
    }
}

/// Handles keyboard navigation while the 5-row root `+` menu is open and the chat field has
/// yielded focus.
private struct RootMenuKeyMonitor: NSViewRepresentable {
    enum Key { case up, down, enter, right, escape }

    let onKey: (Key) -> Bool

    final class Coordinator {
        var parent: RootMenuKeyMonitor
        var monitor: Any?
        init(_ parent: RootMenuKeyMonitor) { self.parent = parent }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            guard let view, let window = view.window, event.window === window else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard mods.isDisjoint(with: [.command, .control, .option]) else { return event }
            let key: Key? = switch event.keyCode {
            case 53: .escape
            case 125: .down
            case 126: .up
            case 36, 76: .enter
            case 124: .right
            default: nil
            }
            guard let key else { return event }
            return coordinator.parent.onKey(key) ? nil : event
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.parent = self
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
}

private struct PickerRow: View {
    let item: Suggestion
    let checked: Bool
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Metrics.rowInset) {
                ReferenceIcon(reference: item.reference, size: Metrics.icon, highlighted: active)
                    .frame(width: Metrics.icon)
                VStack(alignment: .leading, spacing: Theme.Conversation.routineLineGap) {
                    Text(verbatim: item.title)
                        .font(Theme.rowTitle)
                        .foregroundStyle(active ? Color.white : Theme.text)
                    if !item.detail.isEmpty {
                        Text(verbatim: item.detail)
                            .font(Theme.rowDetail)
                            .foregroundStyle(active ? Metrics.selectedText : Theme.secondary)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: Metrics.inset)
                if checked {
                    Image(systemName: "checkmark")
                        .font(Theme.Glyph.menuCheck)
                        .foregroundStyle(active ? Color.white : Theme.text)
                }
            }
            .padding(.horizontal, Metrics.rowInset)
            .frame(height: Metrics.result)
            .background(Color.accentColor.shown(when: active), in: RoundedRectangle(cornerRadius: Metrics.radius))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .clickable()
        .help(item.detail.isEmpty ? item.title : item.detail)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

/// The face of a reference: a teammate's character, an app's mark, or a symbol.
struct ReferenceIcon: View {
    @Environment(AppModel.self) private var model
    let reference: Reference
    var size: CGFloat = 20
    var highlighted = false

    var body: some View {
        switch reference {
        case let .teammate(id):
            if let agent = model.agent(id) { AgentAvatar(agent: agent, size: size, gaze: .zero) }
        case .file:
            Image(systemName: "doc.text").font(Theme.Glyph.reference(size)).foregroundStyle(highlighted ? Color.white : Theme.secondary)
        case let .skill(id):
            Image(systemName: SkillCatalog.template(id: id)?.symbol ?? "sparkles").font(Theme.Glyph.reference(size)).foregroundStyle(highlighted ? Color.white : Theme.secondary)
        case let .connector(id):
            if let connector = model.connector(id) { ConnectorIcon(connector: connector, size: size) }
        case let .slashCommand(command):
            Image(systemName: command.symbol).font(Theme.Glyph.reference(size)).foregroundStyle(highlighted ? Color.white : Theme.secondary)
        }
    }
}

/// The floating list of what @ or / can insert.
struct SuggestionMenu: View {
    let options: [Suggestion]
    let highlighted: Int
    var onHoverIndex: ((Int) -> Void)? = nil
    let onChoose: (Suggestion) -> Void

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                        let active = index == highlighted
                        Button { onChoose(option) } label: {
                            HStack(spacing: Metrics.gap) {
                                ReferenceIcon(reference: option.reference, highlighted: active)
                                    .frame(width: Metrics.icon)
                                Text(verbatim: option.title)
                                    .font(Theme.rowTitle)
                                    .foregroundStyle(active ? Color.white : Theme.text)
                                    .layoutPriority(1)
                                Text(verbatim: option.detail)
                                    .font(Theme.rowDetail)
                                    .foregroundStyle(active ? Metrics.selectedText : Theme.secondary)
                                Spacer(minLength: Theme.actionGap)
                                Text(kind(of: option.reference))
                                    .font(Theme.caption)
                                    .foregroundStyle(active ? Metrics.selectedText : Theme.tertiary)
                            }
                            .lineLimit(1)
                            .padding(.horizontal, Metrics.gap)
                            .frame(height: Metrics.row)
                            .background(Color.accentColor.shown(when: active), in: RoundedRectangle(cornerRadius: Metrics.radius))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableStyle())
                        .id(index)
                        .onHover { over in if over { onHoverIndex?(index) } }
                        .clickable()
                    }
                }
            }
            .frame(height: CGFloat(min(options.count, Metrics.slashLimit)) * Metrics.row)
            .onChange(of: highlighted) { reader.scrollTo(highlighted) }
            .onChange(of: options) { reader.scrollTo(0, anchor: .top) }
        }
        .modifier(FloatingPanel())
    }

    private func kind(of reference: Reference) -> String {
        switch reference {
        case .teammate: "Teammate"
        case .file: "File"
        case .skill: "Skill"
        case .connector: "App"
        case .slashCommand: "Action"
        }
    }
}

/// The menu with nothing to offer still opens, and says where to get something.
struct EmptyMenu: View {
    let trigger: ComposerToken.Trigger

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: trigger == .command ? "book.closed" : "person.2")
                .font(Theme.Glyph.menuRow)
                .foregroundStyle(Theme.secondary)
                .frame(width: 22, height: 22)
            Text(trigger == .command ? "No command or skill matches." : "No teammate or file matches.")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 8)
            if trigger == .command {
                Button("Browse Skills") {
                    NotificationCenter.default.post(name: .musterShowLibrary, object: nil, userInfo: ["section": "skills"])
                }
                .buttonStyle(TextLinkStyle(color: Theme.reference))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .modifier(FloatingPanel())
    }
}

/// 8 pt rows inside 4 pt of padding in a 12 pt panel: concentric.
private struct FloatingPanel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(4)
            .frame(maxWidth: Metrics.slashWidth, alignment: .leading)
            .background(Theme.composer, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hairlineStrong, lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
    }
}

/// Keep the floating list attached to the composer without covering the rest of the window
/// with a hit-testing layer. Outside clicks still reach their original target.
struct MenuClickBoundary: NSViewRepresentable {
    var buttonDrop: CGFloat = Composer.lineRow + Theme.Conversation.fieldInset
    let dismiss: () -> Void

    final class Coordinator {
        var buttonDrop: CGFloat
        var monitor: Any?
        init(buttonDrop: CGFloat) { self.buttonDrop = buttonDrop }
    }

    func makeCoordinator() -> Coordinator { Coordinator(buttonDrop: buttonDrop) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak view] event in
            guard let view, let window = view.window else { return event }
            let point = view.convert(event.locationInWindow, from: nil)
            let button = NSRect(x: 0, y: -Theme.AddMenu.gap - coordinator.buttonDrop,
                                width: Theme.Conversation.target + Theme.Conversation.fieldInset,
                                height: coordinator.buttonDrop)
            if event.window !== window || (!view.bounds.contains(point) && !button.contains(point)) {
                dismiss()
            }
            return event
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.buttonDrop = buttonDrop
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
}
