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
    /// Whether a message may be sent while an answer is running (chats yes, rooms no).
    var queuesWhileBusy = true
    /// Sends with the chips and the picks still in the text.
    let onSend: ([Reference]) -> Void
    let onStop: () -> Void
    /// Runs a built-in `/` action immediately instead of sending a message.
    var onSlashCommand: ((SlashCommand) -> Void)? = nil

    /// Picked from the @ or / menu: they live in the text.
    @State private var picked: [Suggestion] = []
    /// Added with +: they live as chips above the text.
    @State private var chips: [Suggestion] = []
    @State private var highlighted = 0
    /// The text when the person pressed Esc; the menu stays closed until it changes.
    @State private var dismissedAt: String?
    @State private var menuHeight: CGFloat = 0
    @State private var textHeight: CGFloat = ComposerTextView.minHeight
    @State private var focusToken = 0
    @State private var showsPlus = false
    /// Stepping through previous prompts with ↑ / ↓ when the field is empty.
    @State private var historyIndex: Int?
    @State private var draftBeforeHistory = ""

    /// The closures are made anew with every redraw of the chat around the field, as a reply
    /// streams in; what they do reads its state through the owner's storage, so a field that
    /// shows the same thing is not drawn again for them.
    nonisolated static func == (lhs: Composer, rhs: Composer) -> Bool {
        MainActor.assumeIsolated {
            lhs.placeholder == rhs.placeholder && lhs.text == rhs.text && lhs.place == rhs.place
                && lhs.isStreaming == rhs.isStreaming && lhs.queuesWhileBusy == rhs.queuesWhileBusy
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
        return picked.map(\.insert) + names.map { "@" + $0.name } + model.skills.map { "/" + $0.id }
    }

    /// One line of text with its padding: the buttons sit centred on it, and on the last line as
    /// the text grows.
    static let lineRow = ComposerTextView.minHeight + 20

    var body: some View {
        let options = suggestions
        let menuOpen = token != nil
        HStack(alignment: .bottom, spacing: 6) {
            PlusButton { showsPlus.toggle() }
                .popover(isPresented: $showsPlus, arrowEdge: .top) {
                    PlusMenu(place: place, chips: chips, onToggle: toggle, onImport: importFromMac)
                }
                .frame(height: Self.lineRow)

            VStack(alignment: .leading, spacing: 6) {
                if !chips.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(alignment: .bottom, spacing: 6) {
                            ForEach(chips) { chip in
                                if chip.reference.isPicture, let url = model.fileURL(for: chip.reference) {
                                    PictureChip(url: url) { chips.removeAll { $0 == chip } }
                                } else {
                                    Chip(suggestion: chip) { chips.removeAll { $0 == chip } }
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
                            .font(Theme.body)
                            .foregroundStyle(Theme.tertiary)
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
                }
                .padding(.vertical, 10)
            }

            // Empty and idle in a chat: talk with the teammate out loud (ADR 0042).
            if case let .chat(agentID) = place, text.isEmpty, chips.isEmpty, !isStreaming {
                TalkButton(agentID: agentID)
                    .frame(height: Self.lineRow)
                    .transition(.opacity)
            }

            // Text wins: mid-answer it joins the teammate's next step; empty, the button stops it.
            SendButton(
                mode: canSend ? .send : isStreaming ? .stop : .dictate,
                enabled: true
            ) {
                if canSend { send() } else if isStreaming { onStop() } else { dictate() }
            }
            .frame(height: Self.lineRow)
        }
        .padding(.leading, 5)
        .padding(.trailing, 7)
        .padding(.vertical, 3)
        .frame(minHeight: 42)
        .modifier(ComposerSurface())
        // Floats above the field, so opening it never pushes the conversation around.
        .overlay(alignment: .topLeading) {
            if menuOpen {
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
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: MenuHeight.self, value: proxy.size.height)
                })
                // The menu's bottom sits 8 pt above the field's top.
                .offset(y: -(menuHeight + 8))
                .transition(.opacity)
            }
        }
        .onPreferenceChange(MenuHeight.self) { menuHeight = $0 }
        .onChange(of: text) {
            highlighted = 0
            if let idx = historyIndex {
                let history = model.sentPromptHistory(in: place)
                if idx >= history.count || history[idx] != text {
                    historyIndex = nil
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterAttachDroppedFiles)) { note in
            guard let target = note.userInfo?["targetID"] as? UUID,
                  let urls = note.userInfo?["urls"] as? [URL],
                  !urls.isEmpty
            else { return }
            let matchesPlace: Bool = switch place {
            case let .chat(id): id == target
            case let .room(id): id == target
            }
            guard matchesPlace, let owner else { return }
            attachFiles(urls, for: owner)
        }
        .animation(Theme.quick, value: menuOpen)
        .animation(reduceMotion ? nil : Theme.settle, value: chips)
        .animation(reduceMotion ? nil : Theme.settle, value: textHeight)
    }

    // MARK: - Actions

    private func handle(_ key: ComposerTextView.Key, options: [Suggestion]) -> Bool {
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
        if case let .slashCommand(command) = suggestion.reference, let onSlashCommand {
            text = ""
            picked = []
            chips = []
            dismissedAt = nil
            onSlashCommand(command)
            focusToken += 1
            return
        }
        text = ComposerToken.replacing(in: text, with: suggestion.insert)
        if !picked.contains(suggestion) { picked.append(suggestion) }
        focusToken += 1
    }

    private func toggle(_ suggestion: Suggestion) {
        if let index = chips.firstIndex(of: suggestion) {
            chips.remove(at: index)
        } else {
            chips.append(suggestion)
        }
    }

    private func importFromMac() {
        showsPlus = false
        guard let owner else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Attach"
        guard panel.runModal() == .OK else { return }
        attachFiles(panel.urls, for: owner)
    }

    private func attachFiles(_ urls: [URL], for owner: UUID) {
        for url in urls where !url.hasDirectoryPath {
            guard let reference = try? model.importFile(url, for: owner) else { continue }
            chips.append(Suggestion(reference: reference, title: url.lastPathComponent, detail: "", insert: ""))
        }
        focusToken += 1
    }

    /// Finder files and pictures become attachments; text is left to the field. When the
    /// pasteboard has words as well as a picture (a copied web image, say), the words win.
    private func paste(_ board: NSPasteboard) -> Bool {
        guard let owner else { return false }
        let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty {
            for url in files {
                guard let reference = try? model.importFile(url, for: owner) else { continue }
                chips.append(Suggestion(reference: reference, title: url.lastPathComponent, detail: "", insert: ""))
            }
            return true
        }
        guard board.string(forType: .string) == nil,
              let image = NSImage(pasteboard: board),
              let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
              let reference = try? model.importPastedImage(png, for: owner),
              case let .file(_, path) = reference
        else { return false }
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
        let inline = picked.filter { text.contains($0.insert) }.map(\.reference)
        onSend(chips.map(\.reference) + inline)
        picked = []
        chips = []
        dismissedAt = nil
        historyIndex = nil
        draftBeforeHistory = ""
    }
}

private struct MenuHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Starts a call with the teammate: talk, hear it answer, talk again.
private struct TalkButton: View {
    @Environment(AppModel.self) private var model
    let agentID: UUID
    @State private var hovering = false

    var body: some View {
        let inCall = model.call?.agentID == agentID
        Button {
            inCall ? model.endCall() : model.startCall(with: agentID)
        } label: {
            Image(systemName: "waveform")
                .font(Theme.Glyph.composerButton)
                .foregroundStyle(inCall ? Theme.text : Theme.secondary)
                .frame(width: 28, height: 28)
                .background(hovering || inCall ? Theme.hover : Theme.raised, in: Circle())
                .frame(width: 34, height: 34)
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
                .frame(width: 28, height: 28)
                .background(hovering ? Theme.hover : Theme.raised, in: Circle())
                .frame(width: 34, height: 34)
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .help("Attach files, apps and skills")
        .accessibilityLabel("Attach files, apps and skills")
    }
}

/// Something added with +, above the text: an icon, a name, and a way to take it back.
private struct Chip: View {
    let suggestion: Suggestion
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            ReferenceIcon(reference: suggestion.reference, size: 16)
            Text(suggestion.title)
                .font(Theme.control)
                .foregroundStyle(Theme.reference)
                .lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(Theme.Glyph.removeChip)
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Remove \(suggestion.title)")
        }
        .padding(.leading, 6)
        .padding(.trailing, 4)
        .frame(height: 26)
        .background(Theme.reference.opacity(0.12), in: Capsule())
    }
}

/// A picture waiting to go: just the picture, with a way to take it back on hover.
private struct PictureChip: View {
    let url: URL
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        PictureThumbnail(url: url, side: 64)
            .overlay(alignment: .topTrailing) {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(Theme.Glyph.removePicture)
                        .foregroundStyle(Theme.userText)
                        .frame(width: 18, height: 18)
                        .background(Theme.userBubble, in: Circle())
                        .overlay(Circle().strokeBorder(Theme.composer, lineWidth: 1.5))
                }
                .buttonStyle(PressableStyle())
                .offset(x: 5, y: -5)
                .opacity(hovering ? 1 : 0)
                .accessibilityLabel("Remove picture")
            }
            .padding(.top, 5)
            .padding(.trailing, 5)
            .onHover { hovering = $0 }
            .animation(Theme.quick, value: hovering)
    }
}

/// The field's ground: Liquid Glass on macOS 26, where it floats over the conversation. Before
/// it, a 1 pt ring between two concentric fills (21 = 20 + 1), not a stroke: a stroked shape
/// leaves a hard sliver where the straight edge meets the curve.
private struct ComposerSurface: ViewModifier {
    @Environment(\.flatSurfaces) private var flat

    func body(content: Content) -> some View {
        if #available(macOS 26, *), !flat {
            content
                .padding(1)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 21, style: .continuous))
        } else {
            content
                .background(Theme.composer, in: RoundedRectangle(cornerRadius: 20))
                .padding(1)
                .background(Theme.hairlineStrong, in: RoundedRectangle(cornerRadius: 21))
        }
    }
}
