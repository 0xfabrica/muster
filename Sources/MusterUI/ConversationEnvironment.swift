import MusterCore
import SwiftUI

/// What a message's hover actions call to start a reply. Set by the chat or the room that owns the
/// composer, and compared by that owner: a closure here would be new on every redraw, and SwiftUI
/// cannot compare closures.
struct ReplyAction: Equatable {
    let owner: UUID
    let replyingTo: Binding<ChatMessage?>

    @MainActor func callAsFunction(_ message: ChatMessage) {
        replyingTo.wrappedValue = message
    }

    static func == (lhs: ReplyAction, rhs: ReplyAction) -> Bool { lhs.owner == rhs.owner }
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

    /// The row at the top of the view, at once.
    @MainActor func toTop(_ id: UUID) {
        proxy.scrollTo(id, anchor: .top)
    }

    /// The row in the middle of the view, gliding there unless motion is reduced.
    @MainActor func reveal(_ id: UUID, reduceMotion: Bool) {
        withAnimation(reduceMotion ? nil : Theme.settle) { proxy.scrollTo(id, anchor: .center) }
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

private struct LocalFileRootKey: EnvironmentKey {
    // Computed: a stored default would be a global of a non-Sendable type.
    static var defaultValue: URL? { nil }
}

extension EnvironmentValues {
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
