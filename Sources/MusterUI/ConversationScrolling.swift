import AppKit
import SwiftUI

/// Non-observable reference box for tracking scroll-restore state without triggering SwiftUI
/// view-body invalidations on every scroll event.
@MainActor
final class ScrollPositionTracker {
    var topVisibleID: UUID?
    var restoringScroll = false
}

/// Fade the conversation behind the field, keeping the footer on a solid canvas.
struct UnderGlass: ViewModifier {
    @Environment(\.flatSurfaces) private var flat

    func body(content: Content) -> some View {
        if #available(macOS 26, *), !flat {
            // The field floats over the conversation, but the line under it sits on the canvas:
            // a card passing behind those small words would read through them.
            content.background(alignment: .bottom) {
                LinearGradient(
                    stops: [.init(color: Theme.canvas.opacity(0), location: 0), .init(color: Theme.canvas, location: 0.5)],
                    startPoint: .top, endPoint: .bottom
                )
                .ignoresSafeArea()
            }
        } else {
            content.background(Theme.canvas)
        }
    }
}

/// The system's soft edge where the conversation passes under the field, on macOS 26.
struct SoftBottomEdge: ViewModifier {
    @Environment(\.flatSurfaces) private var flat

    func body(content: Content) -> some View {
        if #available(macOS 26, *), !flat {
            content.scrollEdgeEffectStyle(.soft, for: .bottom)
        } else {
            content
        }
    }
}

/// No system frost where the conversation meets the title bar on macOS 26: the header fades it.
struct PlainTopEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}

extension View {
    /// A conversation opens on its latest message, but a short one sits at the top instead of
    /// floating at the bottom over an empty band. Pass `startAtBottom: false` when restoring a
    /// saved scrolled-up position so the initial layout does not fight the restore.
    func conversationAnchor(startAtBottom: Bool = true) -> some View {
        modifier(ConversationAnchor(startAtBottom: startAtBottom))
    }

    /// Keeps the end of a conversation in view while the person is at the end: any change of height
    /// (a card that grows, a status line, an approval) scrolls with it, not only a new message.
    /// Scrolled up to read, nothing moves them. Pass `isAtBottom` to drive a Jump-to-Latest button.
    /// `startAtBottom` is false for a conversation that reopens where the person was reading.
    func followsBottom(startAtBottom: Bool = true, isAtBottom: Binding<Bool>? = nil) -> some View {
        modifier(FollowsBottom(startAtBottom: startAtBottom, isAtBottom: isAtBottom))
    }

    /// Reports the topmost visible row ID while scrolled up, so switching conversations and returning
    /// lands back on the exact message the person was reading.
    func tracksTopVisibleID(_ onChange: @escaping (UUID?) -> Void) -> some View {
        modifier(TopVisibleTracker(onChange: onChange))
    }

    /// Marks a timeline container as a scroll target layout on macOS 15+.
    func timelineScrollTargets() -> some View {
        modifier(TimelineScrollTargets())
    }
}

private struct TopVisibleTracker: ViewModifier {
    let onChange: (UUID?) -> Void

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.onScrollTargetVisibilityChange(idType: UUID.self, threshold: 0.1) { visible in
                onChange(visible.first)
            }
        } else {
            content
        }
    }
}

private struct TimelineScrollTargets: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.scrollTargetLayout()
        } else {
            content
        }
    }
}

private struct FollowsBottom: ViewModifier {
    let startAtBottom: Bool
    let isAtBottom: Binding<Bool>?

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.modifier(FollowsEnd(startAtBottom: startAtBottom, isAtBottom: isAtBottom))
        } else {
            content
        }
    }
}

struct ConversationReach: Equatable {
    let width: CGFloat
    let height: CGFloat
    let top: CGFloat
    let bottom: CGFloat

    var isAtEnd: Bool { height - bottom < 120 }

    /// A divider drag starts with a click too. Rewrapping the transcript must not
    /// detach someone at the end or pull a reader away from an earlier message.
    func shouldFollow(from old: Self, atBottom: Bool, opening: Bool) -> Bool {
        guard atBottom else { return false }
        if old.width > 0, width != old.width { return true }
        let movedUp = top < old.top - 1 && height >= old.height
        return !opening && !movedUp && (height > old.height || !isAtEnd)
    }
}

@available(macOS 15, *)
private struct FollowsEnd: ViewModifier {
    let isAtBottom: Binding<Bool>?
    @State private var position = ScrollPosition()
    @State private var atBottom: Bool
    /// The person just clicked: what grows now is something they opened (a fold, a command's
    /// output, a diff), so it opens downward from where they clicked instead of pushing the
    /// conversation up to keep its end in place.
    @State private var opening = false
    @State private var monitor: Any?
    /// Counts clicks, so each one restarts the wait that ends `opening`.
    @State private var clicks = 0
    @State private var settling = Settling()

    init(startAtBottom: Bool, isAtBottom: Binding<Bool>?) {
        self.isAtBottom = isAtBottom
        _atBottom = State(initialValue: startAtBottom)
    }

    /// The last look once what arrived has settled. A reference, so scheduling it redraws nothing.
    @MainActor private final class Settling {
        var task: Task<Void, Never>?
        var nudge: CGFloat = 0
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .defaultScrollAnchor(atBottom && !opening ? .bottom : .top, for: .sizeChanges)
            // One reading for all of it, because it decides together: a card taller than the reach
            // of the end is not the person scrolling up, and must not stop the following.
            .onScrollGeometryChange(for: ConversationReach.self) { geometry in
                ConversationReach(width: geometry.containerSize.width, height: geometry.contentSize.height,
                                  top: geometry.visibleRect.minY, bottom: geometry.visibleRect.maxY)
            } action: { old, new in
                if new.shouldFollow(from: old, atBottom: atBottom, opening: opening) {
                    if opening { opening = false }
                    return follow(new.height)
                }
                guard atBottom != new.isAtEnd else { return }
                atBottom = new.isAtEnd
                isAtBottom?.wrappedValue = new.isAtEnd
            }
            .onAppear {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                    opening = true
                    clicks += 1
                    return event
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
                settling.task?.cancel()
            }
            // Long enough for what the click opened to lay out; a new click starts it over,
            // and leaving the conversation cancels it.
            .task(id: clicks) {
                guard clicks > 0 else { return }
                do {
                    try await Task.sleep(for: .milliseconds(700))
                    opening = false
                } catch {}
            }
    }

    /// Goes to the end now, and once more when the arrival has settled: a new row is only
    /// estimated while it animates in, so the first scroll can stop short of it.
    private func follow(_ height: CGFloat) {
        toEnd(height)
        settling.task?.cancel()
        settling.task = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, atBottom, !opening else { return }
            toEnd(height)
        }
    }

    /// Past the end, which stops at it. Asking for the bottom edge a second time does nothing: the
    /// position already says "bottom" even when what arrived since has left it short. So this names
    /// a place, and never the same one twice.
    private func toEnd(_ height: CGFloat) {
        settling.nudge = settling.nudge == 0 ? 1 : 0
        position.scrollTo(y: height + settling.nudge)
    }
}

private struct ConversationAnchor: ViewModifier {
    let startAtBottom: Bool

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content
                .defaultScrollAnchor(.top, for: .alignment)
                .defaultScrollAnchor(startAtBottom ? .bottom : .top, for: .initialOffset)
                // Size changes keep the end in place, except right after a click: `FollowsBottom`.
        } else {
            content.defaultScrollAnchor(startAtBottom ? .bottom : .top)
        }
    }
}

/// How much of a conversation is drawn at once.
enum ConversationPage {
    /// Initial visible window when opening a chat or room: small enough to mount in < 16 ms when
    /// switching teammates, while filling a tall macOS viewport with room to scroll up.
    static let initial = 24
    /// How many earlier rows each click of "Show earlier" reveals.
    static let size = 40
}

/// At the top of a long conversation: the older messages are there, one click away.
struct ShowEarlierButton: View {
    let hidden: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(hidden == 1 ? "Show 1 earlier message" : "Show \(min(hidden, ConversationPage.size)) earlier of \(hidden)")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(Theme.hover, in: Capsule())
        }
        .buttonStyle(PressableStyle())
        .frame(maxWidth: .infinity)
        .padding(.bottom, 8)
    }
}

/// Floating circular button that appears above the composer whenever scrolled up in a conversation.
struct JumpToLatestButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(Theme.Glyph.panelRow.weight(.semibold))
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .frame(width: 32, height: 32)
                .background(hovering ? Theme.hover : Theme.composer, in: Circle())
                .overlay(Circle().strokeBorder(Theme.hairlineStrong, lineWidth: 1))
                .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help("Jump to latest")
        .accessibilityLabel("Jump to latest message")
    }
}

/// Translucent accent overlay shown while dragging files from Finder onto a chat or room.
struct FileDropOverlay: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.accentColor.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                )
                .padding(14)
            HStack(spacing: 8) {
                Image(systemName: "paperclip")
                    .font(Theme.Glyph.panelRow)
                Text("Drop files to attach")
                    .font(Theme.rowTitle)
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(Theme.composer, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairlineStrong, lineWidth: 1))
            .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
        }
        .allowsHitTesting(false)
    }
}
