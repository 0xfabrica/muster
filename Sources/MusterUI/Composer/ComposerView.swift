import AppKit
import MusterCore
import SwiftUI

/// The message field. + on the left attaches files, lends apps and loads skills, shown as chips
/// above the text. Typing @ offers teammates and the crew's files; / offers skills and actions.
/// Picks show in blue. ↑ ↓ move, Return or Tab picks, Esc closes. The mic dictates while the field is empty.
struct Composer: View, Equatable {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let placeholder: String
    @Binding var text: String
    let place: ComposerPlace
    let isStreaming: Bool
    /// In a 1-on-1 chat, ties the voice and send buttons to the teammate's color.
    var accentTint: Tint? = nil
    /// Whether a message may be sent while an answer is running (chats yes, rooms no).
    var queuesWhileBusy = true
    /// Sends with the chips and the picks still in the text.
    let onSend: ([Reference]) -> Void
    let onStop: () -> Void
    /// Runs a built-in `/` action immediately instead of sending a message.
    var onSlashCommand: ((SlashCommand) -> Void)? = nil

    /// Picked from the @ or / menu: they live in the text.
    private var picked: [Suggestion] {
        get { model[composer: place].picked }
        nonmutating set { model[composer: place].picked = newValue }
    }
    /// Added with +: they live as chips above the text.
    private var chips: [Suggestion] {
        get { model[composer: place].chips }
        nonmutating set { model[composer: place].chips = newValue }
    }
    @State private var preview: PreviewedFile?
    private var failedFiles: [String] {
        get { model[composer: place].failedFiles }
        nonmutating set { model[composer: place].failedFiles = newValue }
    }
    @State private var highlighted = 0
    /// The text when the person pressed Esc; the menu stays closed until it changes.
    @State private var dismissedAt: String?
    @State private var textHeight: CGFloat = ComposerTextView.minHeight
    @State private var focusToken = 0
    @State private var showsPlus = false
    @State private var startSection: ComposerSection?
    /// Stepping through previous prompts with ↑ / ↓ when the field is empty.
    @State private var historyIndex: Int?
    @State private var draftBeforeHistory = ""

    init(
        placeholder: String,
        text: Binding<String>,
        place: ComposerPlace,
        isStreaming: Bool,
        accentTint: Tint? = nil,
        queuesWhileBusy: Bool = true,
        initialPlus: Bool = false,
        initialPlusSection: ComposerSection? = nil,
        onSend: @escaping ([Reference]) -> Void,
        onStop: @escaping () -> Void,
        onSlashCommand: ((SlashCommand) -> Void)? = nil
    ) {
        self.placeholder = placeholder
        self._text = text
        self.place = place
        self.isStreaming = isStreaming
        self.accentTint = accentTint
        self.queuesWhileBusy = queuesWhileBusy
        self.onSend = onSend
        self.onStop = onStop
        self.onSlashCommand = onSlashCommand
        _showsPlus = State(initialValue: initialPlus || initialPlusSection != nil)
        _startSection = State(initialValue: initialPlusSection)
    }

    /// The closures are made anew with every redraw of the chat around the field, as a reply
    /// streams in; what they do reads its state through the owner's storage, so a field that
    /// shows the same thing is not drawn again for them.
    nonisolated static func == (lhs: Composer, rhs: Composer) -> Bool {
        MainActor.assumeIsolated {
            lhs.placeholder == rhs.placeholder && lhs.text == rhs.text && lhs.place == rhs.place
                && lhs.isStreaming == rhs.isStreaming && lhs.queuesWhileBusy == rhs.queuesWhileBusy
                && lhs.accentTint == rhs.accentTint
        }
    }

    /// Words, or a file on its own (a pasted picture needs no caption).
    private var canSend: Bool {
        let hasFile = chips.contains { if case .file = $0.reference { true } else { false } }
        return (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasFile) && (queuesWhileBusy || !isStreaming)
    }

    private var token: ComposerToken? {
        dismissedAt == text ? nil : ComposerToken.current(in: text)
    }

    private var suggestions: [Suggestion] {
        token == nil ? [] : model.suggestions(for: text, in: place)
    }

    /// Who the field writes to: the teammate, or the room's host for files brought in from the Mac.
    private var owner: UUID? {
        switch place {
        case let .chat(id): id
        case let .room(id): model.roomList.first { $0.id == id }?.hostID
        }
    }

    /// Words drawn as references: every pick, and any teammate named with @ by hand.
    private var highlights: [String] {
        let names: [Agent] = switch place {
        case .chat: model.agents
        // From the list: who is in the room does not change as a reply streams into it.
        case let .room(id): model.roomList.first { $0.id == id }?.memberIDs.compactMap { model.agent($0) } ?? []
        }
        return picked.map(\.insert) + names.map { "@" + $0.name }
    }

    /// One line of text with its padding: the buttons sit centred on it, and on the last line as
    /// the text grows.
    static let lineRow = ComposerTextView.minHeight + 2 * Theme.Conversation.fieldPadding

    var body: some View {
        let options = suggestions
        let menuOpen = token != nil && !showsPlus
        HStack(alignment: .bottom, spacing: 6) {
            PlusButton {
                startSection = nil
                showsPlus.toggle()
            }
            .background {
                Group {
                    Button("Attach files", action: importFromMac)
                        .keyboardShortcut("u", modifiers: .command)
                    Button("Choose skill") {
                        if showsPlus && startSection == .skills {
                            closePlus()
                        } else {
                            startSection = .skills
                            showsPlus = true
                        }
                    }
                    .keyboardShortcut("s", modifiers: [.option, .command])
                }
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
            }
            .frame(height: Self.lineRow)

            VStack(alignment: .leading, spacing: 6) {
                if let failed = failedFiles.first {
                    HStack(spacing: Theme.actionGap) {
                        Label("Couldn’t attach " + failed, systemImage: "exclamationmark.triangle")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.danger)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if failedFiles.count > 1 { Text("+\(failedFiles.count - 1)").font(Theme.meta) }
                        Spacer(minLength: 0)
                        ChromeButton(symbol: "xmark", help: "Dismiss") { failedFiles = [] }
                    }
                    .help(failedFiles.joined(separator: "\n"))
                }
                if !chips.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(alignment: .bottom, spacing: 6) {
                            ForEach(chips) { chip in
                                if chip.reference.isPicture, let url = model.fileURL(for: chip.reference) {
                                    PictureChip(url: url, show: { showFile(chip) }) { chips.removeAll { $0 == chip } }
                                } else {
                                    Chip(suggestion: chip, show: { showFile(chip) }) { chips.removeAll { $0 == chip } }
                                }
                            }
                        }
                    }
                    .scrollIndicators(.never)
                    .padding(.top, 8)
                }
                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(placeholder)
                            .font(Theme.Prose.body)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                    }
                    ComposerTextView(
                        text: $text,
                        highlights: highlights,
                        height: $textHeight,
                        onKey: { key in handle(key, options: options) },
                        onSubmit: { if canSend { send() } },
                        focusToken: focusToken,
                        onPaste: paste
                    )
                    .frame(height: textHeight)
                    .disabled(showsPlus)
                }
                .padding(.vertical, Theme.Conversation.fieldPadding)
            }

            // Empty and idle in a chat: subtle mic to dictate + accented voice wave to talk out loud.
            if case let .chat(agentID) = place, text.isEmpty, chips.isEmpty, !isStreaming {
                SendButton(
                    mode: .dictate,
                    enabled: true,
                    subtle: true
                ) {
                    dictate()
                }
                .frame(height: Self.lineRow)

                TalkButton(agentID: agentID, accentTint: accentTint)
                    .frame(height: Self.lineRow)
                    .transition(.opacity)
            } else {
                // Text wins: mid-answer it joins the teammate's next step; empty, the button stops it.
                SendButton(
                    mode: canSend ? .send : isStreaming ? .stop : .dictate,
                    enabled: true,
                    accentTint: canSend ? accentTint : nil
                ) {
                    if canSend { send() } else if isStreaming { onStop() } else { dictate() }
                }
                .frame(height: Self.lineRow)
            }
        }
        .padding(Theme.Conversation.fieldInset)
        .modifier(ComposerSurface())
        // Floats above the field, anchored by its bottom edge so it never grows downward or
        // pushes the conversation around.
        .overlay(alignment: .topLeading) {
            Color.clear
                .frame(height: 0)
                .overlay(alignment: .bottomLeading) {
                    if showsPlus {
                        let buttonDrop = textHeight
                            + 2 * Theme.Conversation.fieldPadding
                            + 2 * Theme.Conversation.fieldInset
                            + (chips.isEmpty ? 0 : Theme.Conversation.chipHeight + 14)
                        PlusMenu(place: place, section: startSection, choose: selectFromPlus,
                                 onImport: importFromMac, close: closePlus)
                            .id(startSection)
                            .fixedSize(horizontal: false, vertical: true)
                            .background(MenuClickBoundary(buttonDrop: buttonDrop) { showsPlus = false })
                            .padding(.bottom, Theme.AddMenu.gap)
                            .transition(.identity)
                    } else if menuOpen {
                        Group {
                            if options.isEmpty {
                                EmptyMenu(trigger: token?.trigger ?? .command)
                            } else {
                                SuggestionMenu(
                                    options: options,
                                    highlighted: min(highlighted, options.count - 1),
                                    onHoverIndex: { highlighted = $0 },
                                    onChoose: { choose($0) }
                                )
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, Theme.AddMenu.gap)
                        .transition(.opacity)
                    }
                }
        }
        .sheet(item: $preview) { FilePreviewSheet(file: $0) }
        .onChange(of: place) {
            showsPlus = false
            startSection = nil
        }
        .onChange(of: text) {
            showsPlus = false
            highlighted = 0
            if let idx = historyIndex {
                let history = model.sentPromptHistory(in: place)
                if idx >= history.count || history[idx] != text {
                    historyIndex = nil
                }
            }
        }
        .onChange(of: model[composer: place].replyID) { _, target in
            if target != nil { focusToken += 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            showsPlus = false
        }
        .onChange(of: chips.count) { old, new in
            if new > old && !showsPlus { focusToken += 1 }
        }
        .animation(Theme.quick, value: menuOpen)
        .animation(reduceMotion ? nil : Theme.settle, value: chips)
        .animation(reduceMotion ? nil : Theme.settle, value: textHeight)
    }

    // MARK: - Actions

    private func handle(_ key: ComposerTextView.Key, options: [Suggestion]) -> Bool {
        if showsPlus && key == .escape {
            closePlus()
            return true
        }
        if token == nil {
            switch key {
            case .up where historyIndex != nil || text.isEmpty:
                let history = model.sentPromptHistory(in: place)
                guard !history.isEmpty else { return false }
                let next: Int
                if let current = historyIndex {
                    next = min(current + 1, history.count - 1)
                } else {
                    draftBeforeHistory = text
                    next = 0
                }
                historyIndex = next
                text = history[next]
                return true
            case .down where historyIndex != nil:
                let history = model.sentPromptHistory(in: place)
                guard let current = historyIndex else { return false }
                if current == 0 {
                    historyIndex = nil
                    text = draftBeforeHistory
                } else {
                    let prev = current - 1
                    historyIndex = prev
                    text = prev < history.count ? history[prev] : draftBeforeHistory
                }
                return true
            default:
                return false
            }
        }
        switch key {
        case .escape:
            dismissedAt = text
            return true
        case .up, .down:
            guard !options.isEmpty else { return true }
            let step = key == .down ? 1 : -1
            highlighted = (min(highlighted, options.count - 1) + step + options.count) % options.count
            return true
        case .tab, .enter:
            guard !options.isEmpty else { return key == .tab }
            choose(options[min(highlighted, options.count - 1)])
            return true
        }
    }

    private func choose(_ suggestion: Suggestion) {
        if case .skill = suggestion.reference {
            var selection = model[composer: place]
            text = selection.addSkill(suggestion, replacingTokenIn: text)
            model[composer: place] = selection
            dismissedAt = nil
            focusToken += 1
            return
        }
        if case let .slashCommand(command) = suggestion.reference, let onSlashCommand {
            text = ""
            picked = []
            dismissedAt = nil
            onSlashCommand(command)
            focusToken += 1
            return
        }
        text = ComposerToken.replacing(in: text, with: suggestion.insert)
        if !picked.contains(suggestion) { picked.append(suggestion) }
        focusToken += 1
    }

    private func closePlus() {
        showsPlus = false
        focusToken += 1
    }

    private func selectFromPlus(_ suggestion: Suggestion) {
        closePlus()
        if case let .slashCommand(command) = suggestion.reference {
            onSlashCommand?(command)
            return
        }
        if let index = chips.firstIndex(where: { $0.reference == suggestion.reference }) {
            chips.remove(at: index)
        } else {
            chips.append(suggestion)
        }
    }

    private func importFromMac() {
        showsPlus = false
        guard owner != nil else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Attach"
        guard panel.runModal() == .OK else { return }
        model.attachFiles(panel.urls, in: place)
    }

    private func showFile(_ chip: Suggestion) {
        guard let url = model.fileURL(for: chip.reference) else {
            failedFiles = [chip.title]
            return
        }
        preview = PreviewedFile(url: url)
    }

    /// Finder files and pictures become attachments; text is left to the field. When the
    /// pasteboard has words as well as a picture (a copied web image, say), the words win.
    private func paste(_ board: NSPasteboard) -> Bool {
        guard let owner else { return false }
        let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty {
            model.attachFiles(files, in: place)
            return true
        }
        guard board.string(forType: .string) == nil,
              let image = NSImage(pasteboard: board),
              let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return false }
        guard let reference = try? model.importPastedImage(png, for: owner),
              case let .file(_, path) = reference
        else {
            failedFiles = ["image"]
            return true
        }
        failedFiles = []
        chips.append(Suggestion(reference: reference, title: (path as NSString).lastPathComponent, detail: "", insert: ""))
        return true
    }

    /// Starts macOS dictation in the field; the words land in the text like typing.
    private func dictate() {
        focusToken += 1
        DispatchQueue.main.async {
            NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
        }
    }

    private func send() {
        if chips.isEmpty, let command = model.matchingSlashCommand(for: text, in: place), let onSlashCommand {
            text = ""
            picked = []
            dismissedAt = nil
            onSlashCommand(command)
            return
        }
        // A pick whose word was deleted from the text no longer counts.
        let references = model[composer: place].references(in: text)
        let missing = references.compactMap { reference -> String? in
            guard case let .file(_, path) = reference, model.fileURL(for: reference) == nil else { return nil }
            return (path as NSString).lastPathComponent
        }
        guard missing.isEmpty else {
            failedFiles = missing
            return
        }
        onSend(references)
        model[composer: place] = ComposerSelection()
        dismissedAt = nil
        historyIndex = nil
        draftBeforeHistory = ""
    }
}

/// Starts a call with the teammate: talk, hear it answer, talk again.
private struct TalkButton: View {
    @Environment(AppModel.self) private var model
    let agentID: UUID
    var accentTint: Tint? = nil
    @State private var hovering = false

    var body: some View {
        let inCall = model.call?.agentID == agentID
        let fill = accentTint.map { Theme.userBubble(for: $0) } ?? Theme.userBubble
        let fg = accentTint == nil ? Theme.userText : Color.white
        Button {
            inCall ? model.endCall() : model.startCall(with: agentID)
        } label: {
            Image(systemName: "waveform")
                .font(Theme.Glyph.composerButton)
                .foregroundStyle(fg)
                .frame(width: Theme.Conversation.button, height: Theme.Conversation.button)
                .background(fill.opacity(hovering || inCall ? Theme.Conversation.sendHover : 1), in: Circle())
                .frame(width: Theme.Conversation.target, height: Theme.Conversation.target)
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help(inCall ? "End the call" : "Talk out loud: it listens, answers aloud, and listens again")
        .accessibilityLabel(inCall ? "End the call" : "Start a call")
    }
}

/// The round + on the left of the field.
private struct PlusButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(Theme.Glyph.composerButton)
                .foregroundStyle(Theme.secondary)
                .frame(width: Theme.Conversation.button, height: Theme.Conversation.button)
                .background(hovering ? Theme.Conversation.buttonHover : Theme.Conversation.buttonFill, in: Circle())
                .frame(width: Theme.Conversation.target, height: Theme.Conversation.target)
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help("Attach files (⌘U), skills (⌥⌘S) or apps")
        .accessibilityLabel("Attach files, apps and skills")
    }
}

/// Something added with +, above the text: an icon, a name, and a way to take it back.
private struct Chip: View {
    let suggestion: Suggestion
    let show: () -> Void
    let onRemove: () -> Void
    @State private var hovered = false

    private var label: some View {
        HStack(spacing: Theme.Conversation.panelActionGap) {
            ReferenceIcon(reference: suggestion.reference, size: Theme.Conversation.chipIcon)
            Text(suggestion.title)
                .font(Theme.control)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: Theme.Conversation.chipTitleLimit)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Theme.reference)
    }

    var body: some View {
        HStack(spacing: Theme.actionGap) {
            if case .file = suggestion.reference {
                Button(action: show) { label }
                    .buttonStyle(PressableStyle())
                    .clickable()
                    .onHover { hovered = $0 }
                    .help("Preview " + suggestion.title)
            } else {
                label
            }
            RemoveAttachment(name: suggestion.title, action: onRemove)
        }
        .padding(.leading, Theme.Conversation.rowPadding)
        .padding(.trailing, Theme.actionGap)
        .frame(height: Theme.Conversation.chipHeight)
        .background(Theme.reference.opacity(hovered ? 0.20 : 0.12), in: Capsule())
    }
}

private struct RemoveAttachment: View {
    let name: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(Theme.Glyph.removeChip)
                .foregroundStyle(hovered ? Theme.text : Theme.secondary)
                .frame(width: Theme.Conversation.chipClose, height: Theme.Conversation.chipClose)
                .background(hovered ? Theme.selected : Theme.composer, in: Circle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovered = $0 }
        .clickable()
        .help("Remove " + name)
        .accessibilityLabel("Remove " + name)
    }
}

private struct PictureChip: View {
    let url: URL
    let show: () -> Void
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: show) {
            PictureThumbnail(url: url, side: Theme.Conversation.draftPicture)
                .opacity(hovering ? Theme.Conversation.sendHover : 1)
        }
        .buttonStyle(PressableStyle())
        .clickable()
        .help("Preview " + url.lastPathComponent)
        .overlay(alignment: .topTrailing) {
            RemoveAttachment(name: url.lastPathComponent, action: onRemove)
                .padding(Theme.actionGap)
                .opacity(hovering ? 1 : 0)
        }
        .onHover { hovering = $0 }
    }
}

private struct ComposerSurface: ViewModifier {
    func body(content: Content) -> some View {
        // Concentric fills avoid seams where a stroked capsule meets its straight sides.
        let radius = Theme.Conversation.fieldRadius
        let rim = Theme.Conversation.rim
        content.background {
            RoundedRectangle(cornerRadius: radius - rim)
                .fill(Theme.composer)
                .padding(rim)
                .background(Theme.composerBorder, in: RoundedRectangle(cornerRadius: radius))
                .shadow(color: Theme.Conversation.fieldShadow, radius: Theme.Conversation.shadowRadius, y: Theme.Conversation.shadowY)
                .allowsHitTesting(false)
        }
    }
}
