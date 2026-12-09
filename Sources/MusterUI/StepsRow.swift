import MusterCore
import SwiftUI

/// A run of quiet steps folded into one line: what was done and how many. Opens to the steps.
/// While the turn goes on it is the one line at work: a spinner, and what runs now or how long
/// the model has been thinking, in place of a status line that comes and goes under it.
///
/// Open, it stays out of the way: its line pins to the top while the person reads through it, so
/// it closes from anywhere, and once they have read past it and it has left the top of the view,
/// it closes on its own, out of sight. Scrolling back up above it leaves it open.
struct StepsRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.conversationScroller) private var scroller
    let steps: [ChatMessage]
    let agentID: UUID
    /// The turn is still going and this is its latest stretch.
    let isLive: Bool
    /// Since when the model has been thinking about its next step, while it is.
    var thinkingSince: Date?
    @State private var open = false
    @State private var hovering = false
    /// A long run opens on its latest steps; the rest wait for a click.
    @State private var showsAll = false
    /// How far down the open fold its line is pinned, while its own line has scrolled away.
    @State private var pin: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let opensWith = 20
    private static let lineHeight: CGFloat = 30

    /// Where the open fold sits in the view: how far to pin its line, and whether it has gone
    /// past the top. Closed, it reports nothing, so scrolling costs it nothing.
    private struct Place: Equatable {
        var pin: CGFloat = 0
        var passed = false
    }

    private var activities: [Activity] { steps.compactMap(\.activity) }

    /// What the line says it is doing now: the command itself while one runs, the step otherwise.
    private var doing: String? {
        guard isLive, let step = activities.last(where: { $0.status == .running }) else { return nil }
        return switch step.kind {
        case .command: Activity.command(step.subject, shownIn: model.workspace(for: agentID).root)
        case .web: step.subject
        default: step.present
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            line { open.toggle() }

            if open {
                VStack(alignment: .leading, spacing: 6) {
                    let hidden = showsAll ? 0 : max(0, steps.count - Self.opensWith)
                    if hidden > 0 {
                        Button("Show \(hidden) earlier") { showsAll = true }
                            .buttonStyle(.textLink)
                            .font(Theme.rowDetail)
                            .padding(.leading, 4)
                            .padding(.vertical, 4)
                    }
                    ForEach(steps.dropFirst(hidden)) { step in
                        if let activity = step.activity {
                            ActivityCard(message: step, activity: activity, agentID: agentID)
                        }
                    }
                }
                .padding(.leading, 4)
                .padding(.bottom, 6)
                .padding(.top, 4)
                .transition(.opacity)
            }
        }
        // Loose in the conversation, like a line of text: no box around it.
        .frame(maxWidth: Theme.cardWidth, alignment: .leading)
        .overlay(alignment: .topLeading) {
            if pin > 0 {
                line(close)
                    // As wide as the fold, so no step reads through beside it.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.canvas)
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
                    .offset(y: pin)
                    // The line in its place says the same to VoiceOver.
                    .accessibilityHidden(true)
            }
        }
        .onGeometryChange(for: Place.self) { [open, lineHeight = Self.lineHeight] proxy in
            guard open else { return Place() }
            let frame = proxy.frame(in: .scrollView)
            return Place(
                pin: min(max(0, -frame.minY), max(0, frame.height - lineHeight)),
                passed: frame.maxY < 0
            )
        } action: { place in
            pin = place.pin
            if place.passed { fold() }
        }
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : Theme.settle, value: open)
        .animation(Theme.quick, value: hovering)
        .animation(Theme.quick, value: isLive)
    }

    /// The fold's one line: in its place it opens and closes; pinned, it closes.
    private func line(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                ZStack {
                    if isLive {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .font(Theme.Glyph.stepDone)
                            .foregroundStyle(Theme.tertiary)
                    }
                }
                .frame(width: 16, height: 16)
                Text(Activity.summary(of: activities))
                    .font(Theme.stepSummary)
                    .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                // "Ran 8 commands" already counts; a mixed run gets the total.
                if Set(activities.map(\.kind)).count > 1 {
                    Text("\(steps.count)")
                        .font(Theme.meta)
                        .foregroundStyle(Theme.tertiary)
                }
                Image(systemName: "chevron.right")
                    .font(Theme.Glyph.rowChevron)
                    .foregroundStyle(Theme.tertiary)
                    .rotationEffect(.degrees(open ? 90 : 0))
                now
            }
            .padding(.horizontal, 8)
            .frame(height: Self.lineHeight)
            .background(hovering ? Theme.hover : .clear, in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.quiet)
        .accessibilityLabel("\(Activity.summary(of: activities)), \(steps.count) activities")
        .accessibilityHint(open ? "Hides them" : "Shows each one")
    }

    /// Closed from its pinned line: the conversation comes back to the closed line, where the
    /// person was, instead of to whatever followed the steps.
    private func close() {
        fold()
        scroller?.toTop(steps[0].id)
    }

    /// Closes at once, without the opening animation backwards: read past and gone above the
    /// view, it folds where nobody is looking, and what is in view stays put, since the
    /// conversation keeps its end in place as its size changes.
    private func fold() {
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) {
            open = false
            showsAll = false
            pin = 0
        }
    }

    /// The live part of the line, quiet after the summary.
    @ViewBuilder
    private var now: some View {
        if let doing {
            ShimmerText(text: doing, font: .monospacedSystemFont(ofSize: 11.5, weight: .regular))
                .id(doing)
                .transition(.opacity)
        } else if isLive, let thinkingSince {
            // Seconds change once a second, not every frame.
            TimelineView(.periodic(from: thinkingSince, by: 1)) { context in
                ShimmerText(text: "Thinking · \(max(0, Int(context.date.timeIntervalSince(thinkingSince)))) s")
                    .monospacedDigit()
            }
            .transition(.opacity)
        }
    }
}
