import AppKit
import MusterCore
import SwiftUI
import Testing
@testable import MusterUI

@MainActor
@Suite(.serialized)
struct ComposerLayoutTests {
    @MainActor @Observable
    fileprivate final class Draft {
        var text = String(repeating: "A draft that wraps when the panel opens. ", count: 9)
        var height = ComposerTextView.minHeight
        var covered = false
        var submissions = 0
    }

    private struct Field: View {
        @Bindable var draft: Draft

        var body: some View {
            ComposerTextView(
                text: $draft.text, highlights: [], height: $draft.height,
                onKey: { _ in false }, onSubmit: { draft.submissions += 1 }
            )
            .frame(height: draft.height)
            .disabled(draft.covered)
        }
    }

    private func editor(in node: NSView) -> NSTextView? {
        if let text = node as? NSTextView { return text }
        for child in node.subviews {
            if let text = editor(in: child) { return text }
        }
        return nil
    }

    private func settle(_ host: NSView) async {
        // Drain the width measurement, then lay out the height SwiftUI received.
        for _ in 0..<2 {
            host.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        host.layoutSubtreeIfNeeded()
    }

    @Test func resizingReflowsAnUnchangedDraft() async throws {
        let draft = Draft()
        let original = draft.text
        let host = NSHostingView(rootView: Field(draft: draft))
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: 680, height: 200)
        await settle(host)
        let view = try #require(editor(in: host))
        let layout = try #require(view.layoutManager)
        let line = layout.defaultLineHeight(for: Theme.bodyNS)
        let wide = draft.height
        #expect(wide > line)
        #expect(wide < line * ComposerTextView.maxLines)
        view.setSelectedRange(NSRange(location: 12, length: 3))
        host.setFrameSize(NSSize(width: 200, height: 200))
        await settle(host)
        #expect(draft.height == line * ComposerTextView.maxLines)
        #expect(view.enclosingScrollView?.hasVerticalScroller == true)
        host.setFrameSize(NSSize(width: 680, height: 200))
        await settle(host)
        #expect(draft.height == wide)
        #expect(view.enclosingScrollView?.hasVerticalScroller == false)
        #expect(view.string == original)
        #expect(view.selectedRange() == NSRange(location: 12, length: 3))
    }

    @Test func floatingPanelBlocksEditingAndSubmission() async throws {
        let draft = Draft()
        let host = NSHostingView(rootView: Field(draft: draft))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        host.sizingOptions = []
        window.contentView = host
        await settle(host)
        let view = try #require(editor(in: host))
        try #require(window.makeFirstResponder(view))
        draft.covered = true
        await settle(host)
        #expect(window.firstResponder !== view)
        #expect(!view.isEditable)
        #expect(!view.isSelectable)
        _ = view.delegate?.textView?(view, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(draft.submissions == 0)
        draft.covered = false
        await settle(host)
        #expect(view.isEditable)
        #expect(view.isSelectable)
        #expect(window.firstResponder === view)
    }

    private struct ComposerHost: View {
        let model: AppModel
        let place: ComposerPlace
        @Bindable var draft: Draft
        var initialPlus = false
        var initialPlusSection: ComposerSection? = nil

        var body: some View {
            VStack(spacing: 0) {
                Spacer()
                Composer(
                    placeholder: "Message Lead",
                    text: $draft.text,
                    place: place,
                    isStreaming: false,
                    initialPlus: initialPlus,
                    initialPlusSection: initialPlusSection,
                    onSend: { _ in draft.submissions += 1 },
                    onStop: {}
                )
                .padding(.horizontal, 24)
                .padding(.bottom, 36)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(model)
        }
    }

    private func allViews(in node: NSView) -> [NSView] {
        [node] + node.subviews.flatMap { allViews(in: $0) }
    }

    private func searchField(in node: NSView) -> NSTextField? {
        allViews(in: node)
            .compactMap { $0 as? NSTextField }
            .first { $0.isEditable && $0.placeholderString == "Search" }
    }

    private func composerEditor(in node: NSView) -> NSTextView? {
        allViews(in: node)
            .compactMap { $0 as? NSTextView }
            .first { !($0.delegate is NSTextField) }
    }

    private final class EmptySecrets: SecretStore, @unchecked Sendable {
        func secret(for key: String) -> String? { nil }
        func setSecret(_ value: String?, for key: String) throws {}
    }

    private func makeOfflineModel(in dir: URL, keepDemoConversations: Bool = false) throws -> AppModel {
        let store = StateStore(fileURL: dir.appendingPathComponent("state.json"))
        var state = AppState.demo()
        if !keepDemoConversations {
            state.conversations = []
            if let lead = state.agents.first {
                state.updateConversation(for: lead.id) { conversation in
                    conversation.messages.append(ChatMessage(role: .user, content: "Hello"))
                }
            }
        }
        state.connectors = []
        try store.save(state)
        return AppModel(store: store, secrets: EmptySecrets(), oauthFetch: { request in
            (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
    }

    private func makeModelWithSkills() throws -> (AppModel, UUID, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = try makeOfflineModel(in: dir)
        let lead = try #require(model.agents.first)
        _ = try model.installSkill(SkillTemplate(
            id: "invoice-chaser", name: "Invoice Chaser",
            summary: "Writes polite reminders for unpaid invoices.",
            category: "Writing", symbol: "sparkles", body: "Follow up politely."
        ))
        for n in 1...12 {
            _ = try model.installSkill(SkillTemplate(
                id: "helper-\(n)", name: "Helper \(n)",
                summary: "Helps with task \(n).",
                category: "Writing", symbol: "pencil", body: "Do task \(n)."
            ))
        }
        return (model, lead.id, dir)
    }

    @Test func skillsPickerAnchorsAboveComposerAndReceivesSearchKeys() async throws {
        let (model, leadID, dir) = try makeModelWithSkills()
        defer { try? FileManager.default.removeItem(at: dir) }
        let draft = Draft()
        draft.text = ""
        let place = ComposerPlace.chat(leadID)
        let host = NSHostingView(rootView: ComposerHost(
            model: model, place: place, draft: draft, initialPlusSection: .skills
        ))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 760),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        host.sizingOptions = []
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        await settle(host)

        let chatView = try #require(composerEditor(in: host))
        let search = try #require(searchField(in: host))

        // Picker search field sits strictly above the composer in window coordinates (AppKit +y is up).
        let chatRect = chatView.convert(chatView.bounds, to: nil)
        let searchRect = search.convert(search.bounds, to: nil)
        #expect(searchRect.minY > chatRect.maxY)

        // Focus moved out of the chat editor and into the picker's search field.
        #expect(!chatView.isEditable)
        #expect(window.firstResponder !== chatView)
        let activeEditor = window.firstResponder as? NSTextView
        #expect(window.firstResponder === search || activeEditor?.delegate === search)

        // Typing into search filters to Invoice Chaser without touching the chat draft.
        search.stringValue = "invo"
        search.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: search))
        await settle(host)
        #expect(draft.text.isEmpty)

        // Pressing Return applies the skill chip, closes the picker, and returns focus to chat.
        let editorForCommand = search.currentEditor() as? NSTextView ?? NSTextView()
        let handled = search.delegate?.control?(search, textView: editorForCommand, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(handled == true)
        await settle(host)

        #expect(model[composer: place].chips.map(\.reference) == [.skill("invoice-chaser")])
        #expect(searchField(in: host) == nil)
        #expect(chatView.isEditable)
        #expect(window.firstResponder === chatView)
    }

    @Test func slashInvoTabAppliesSkillKeepingDraftAndStaysAboveComposer() async throws {
        let (model, leadID, dir) = try makeModelWithSkills()
        defer { try? FileManager.default.removeItem(at: dir) }
        let draft = Draft()
        draft.text = "Follow up on Madrid /invo"
        let place = ComposerPlace.chat(leadID)
        let host = NSHostingView(rootView: ComposerHost(model: model, place: place, draft: draft))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 760),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        host.sizingOptions = []
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        await settle(host)

        let chatView = try #require(composerEditor(in: host))
        let chatRect = chatView.convert(chatView.bounds, to: nil)

        // The floating slash menu contains an NSScrollView anchored strictly above the composer.
        let menuScroll = allViews(in: host)
            .compactMap { $0 as? NSScrollView }
            .first { $0 !== chatView.enclosingScrollView }
        let scroll = try #require(menuScroll)
        let scrollRect = scroll.convert(scroll.bounds, to: nil)
        #expect(scrollRect.minY > chatRect.maxY)

        // Tab applies the skill chip while preserving the earlier draft words.
        let handled = chatView.delegate?.textView?(chatView, doCommandBy: #selector(NSResponder.insertTab(_:)))
        #expect(handled == true)
        await settle(host)

        #expect(draft.text == "Follow up on Madrid ")
        #expect(model[composer: place].chips.map(\.reference) == [.skill("invoice-chaser")])
        #expect(window.firstResponder === chatView)
    }

    @Test func rootPlusMenuAnchorsAboveComposer() async throws {
        let (model, leadID, dir) = try makeModelWithSkills()
        defer { try? FileManager.default.removeItem(at: dir) }
        let draft = Draft()
        draft.text = ""
        let place = ComposerPlace.chat(leadID)
        let host = NSHostingView(rootView: ComposerHost(
            model: model, place: place, draft: draft, initialPlus: true
        ))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 760),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        host.sizingOptions = []
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        await settle(host)

        let chatView = try #require(composerEditor(in: host))
        let chatRect = chatView.convert(chatView.bounds, to: nil)
        // MenuClickBoundary is the NSView backing the root PlusMenu card.
        let menuView = allViews(in: host).first {
            let rect = $0.convert($0.bounds, to: nil)
            return abs(rect.width - (Theme.AddMenu.width + 2 * Theme.AddMenu.inset)) < 2
                && rect.height > 120
        }
        let card = try #require(menuView)
        let cardRect = card.convert(card.bounds, to: nil)
        #expect(cardRect.minY > chatRect.maxY)
        #expect(!chatView.isEditable)
    }

    @Test func sidebarOmitsWaitingStripWhenItemsNeedAttention() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = try makeOfflineModel(in: dir, keepDemoConversations: true)
        let lead = try #require(model.agents.first)
        model.selectedAgentID = lead.id
        #expect(!model.attentionItems.isEmpty)

        var query = ""
        let binding = Binding(get: { query }, set: { query = $0 })
        let sidebar = Sidebar(
            query: binding,
            onNewTeammate: {}, onNewRoom: {}, onEdit: { _ in }, onEditRoom: { _ in },
            onOpenLibrary: {}, onOpenProfile: {}, onOpenPalette: {},
            userName: "Marta"
        ).environment(model)
        let host = NSHostingView(rootView: sidebar)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Theme.sidebarWidth, height: 760),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        host.sizingOptions = []
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        await settle(host)

        // Without the "Waiting for you" block, the crew list starts immediately below the
        // title band and the Library row (height 32 + 8 bottom padding).
        let scroll = try #require(allViews(in: host).compactMap { $0 as? NSScrollView }.first)
        let scrollRect = scroll.convert(scroll.bounds, to: nil)
        let topOffset = host.bounds.height - scrollRect.maxY
        #expect(topOffset <= Theme.titleBand + 48)
    }

    @Test func skillsPickerEscapeClearsQueryThenClosesAndRestoresFocus() async throws {
        let (model, leadID, dir) = try makeModelWithSkills()
        defer { try? FileManager.default.removeItem(at: dir) }
        let draft = Draft()
        draft.text = ""
        let place = ComposerPlace.chat(leadID)
        let host = NSHostingView(rootView: ComposerHost(
            model: model, place: place, draft: draft, initialPlusSection: .skills
        ))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 760),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        host.sizingOptions = []
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        await settle(host)

        let chatView = try #require(composerEditor(in: host))
        let search = try #require(searchField(in: host))
        search.stringValue = "invo"
        search.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: search))
        await settle(host)

        let editorForCommand = search.currentEditor() as? NSTextView ?? NSTextView()
        // First Escape clears the search query and keeps the picker open.
        _ = search.delegate?.control?(search, textView: editorForCommand, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        await settle(host)
        #expect(search.stringValue.isEmpty)
        #expect(searchField(in: host) != nil)

        // Second Escape closes the picker (started directly in Skills) and restores chat focus.
        _ = search.delegate?.control?(search, textView: editorForCommand, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        await settle(host)
        #expect(searchField(in: host) == nil)
        #expect(chatView.isEditable)
        #expect(window.firstResponder === chatView)
    }
}
