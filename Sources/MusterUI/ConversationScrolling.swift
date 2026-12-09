import AppKit
import SwiftUI

/// Non-observable reference box for tracking scroll-restore state without triggering SwiftUI
/// view-body invalidations on every scroll event.
@MainActor
final class ScrollPositionTracker {
    var topVisibleID: UUID?
    var restoringScroll = false
}

/// Behind the floating message field. With glass the conversation shows through; without it
/// (before macOS 26, and in snapshots) the field sits on the canvas as it always did.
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
    func followsBottom(_ proxy: ScrollViewProxy, to anchor: some Hashable, isAtBottom: Binding<Bool>? = nil) -> some View {
        modifier(FollowsBottom(proxy: proxy, anchor: AnyHashable(anchor), isAtBottom: isAtBottom))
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
    let proxy: ScrollViewProxy
    let anchor: AnyHashable
    let isAtBottom: Binding<Bool>?
    @State private var atBottom = true
    /// The person just clicked: what grows now is something they opened (a fold, a command's
    /// output, a diff), so it opens downward from where they clicked instead of pushing the
    /// conversation up to keep its end in place.
    @State private var opening = false
    @State private var monitor: Any?
    /// Counts clicks, so each one restarts the wait that ends `opening`.
    @State private var clicks = 0

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content
                .defaultScrollAnchor(opening ? .top : .bottom, for: .sizeChanges)
                // Within a short reach of the end counts as at the end.
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentSize.height - geometry.visibleRect.maxY < 120
                } action: { _, now in
                    atBottom = now
                    isAtBottom?.wrappedValue = now
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentSize.height
                } action: { old, new in
                    guard atBottom, !opening, new > old else { return }
                    proxy.scrollTo(anchor, anchor: .bottom)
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
        } else {
            content
        }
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
