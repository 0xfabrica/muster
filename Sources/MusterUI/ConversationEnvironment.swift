import MusterCore
import SwiftUI

/// What a message's hover actions call to start a reply. Set by the chat or the room that owns the
/// composer, and compared by that owner: a closure here would be new on every redraw, and SwiftUI
/// cannot compare closures.
struct ReplyAction: Equatable {
    let place: ComposerPlace
    let model: AppModel

    @MainActor func callAsFunction(_ message: ChatMessage) {
        model[composer: place].replyID = message.id
    }

    static func == (lhs: ReplyAction, rhs: ReplyAction) -> Bool { lhs.place == rhs.place && lhs.model === rhs.model }
}

private struct ReplyActionKey: EnvironmentKey {
    // Computed: a stored default would be a global of a non-Sendable type.
    static var defaultValue: ReplyAction? { nil }
}

/// Moves a conversation to one of its rows: a closed fold back to the top, a quoted message into
/// view. Set by the chat that owns the scroll view. A value compared by its conversation, not a
/// closure: SwiftUI cannot compare closures, so a new one on every redraw of a streaming chat would
/// redraw every row that reads it.
struct ConversationScroller: Equatable {
    let conversation: UUID
    let proxy: ScrollViewProxy
    let target: Binding<UUID?>

    /// The row at the top of the view, at once.
    @MainActor func toTop(_ id: UUID) {
        proxy.scrollTo(id, anchor: .top)
    }

    /// The owner loads earlier rows before centering a quote outside the current page.
    @MainActor func reveal(_ id: UUID) {
        target.wrappedValue = id
    }

    static func == (lhs: ConversationScroller, rhs: ConversationScroller) -> Bool { lhs.conversation == rhs.conversation }
}

private struct ConversationScrollerKey: EnvironmentKey {
    // Computed: a stored default would be a global of a non-Sendable type.
    static var defaultValue: ConversationScroller? { nil }
}

/// Actions on bubbles inside a teammate chat: edit & resend a prompt, or retry the last reply.
/// Compared by its owner and idle/regenerate flags so streaming never invalidates unchanged rows.
struct MessageFlowActions: Equatable {
    let owner: UUID
    let canRegenerate: Bool
    let isStreaming: Bool
    let onEdit: @MainActor (ChatMessage) -> Void
    let onRegenerate: @MainActor () -> Void

    static func == (lhs: MessageFlowActions, rhs: MessageFlowActions) -> Bool {
        lhs.owner == rhs.owner && lhs.canRegenerate == rhs.canRegenerate && lhs.isStreaming == rhs.isStreaming
    }
}

private struct MessageFlowActionsKey: EnvironmentKey {
    static var defaultValue: MessageFlowActions? { nil }
}

private struct NarrowConversationKey: EnvironmentKey {
    static let defaultValue = false
}

private struct LocalFileRootKey: EnvironmentKey {
    // Computed: a stored default would be a global of a non-Sendable type.
    static var defaultValue: URL? { nil }
}

extension EnvironmentValues {
    /// The conversation is too narrow for a reply's actions to fit beside its bubble.
    var narrowConversation: Bool {
        get { self[NarrowConversationKey.self] }
        set { self[NarrowConversationKey.self] = newValue }
    }

    /// The folder a message's file paths are relative to: its teammate's project or workspace.
    var localFileRoot: URL? {
        get { self[LocalFileRootKey.self] }
        set { self[LocalFileRootKey.self] = newValue }
    }

    var replyToMessage: ReplyAction? {
        get { self[ReplyActionKey.self] }
        set { self[ReplyActionKey.self] = newValue }
    }

    var conversationScroller: ConversationScroller? {
        get { self[ConversationScrollerKey.self] }
        set { self[ConversationScrollerKey.self] = newValue }
    }

    var messageFlowActions: MessageFlowActions? {
        get { self[MessageFlowActionsKey.self] }
        set { self[MessageFlowActionsKey.self] = newValue }
    }
}

extension View {
    /// Tells the rows inside when the column has lost its full reading width.
    func tellsNarrow() -> some View { modifier(TellsNarrow()) }
}

private struct TellsNarrow: ViewModifier {
    @State private var narrow = false

    func body(content: Content) -> some View {
        content
            .environment(\.narrowConversation, narrow)
            .onGeometryChange(for: Bool.self) { $0.size.width < Theme.readingWidth + 56 } action: { narrow = $0 }
    }
}
