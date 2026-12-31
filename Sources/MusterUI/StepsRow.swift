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
    @Environment(\.stepsOpen) private var startsOpen
    @State private var open = false
    @State private var hovering = false
    /// A long run opens on its latest steps; the rest wait for a click.
    @State private var showsAll = false
    /// How far down the open fold its line is pinned, while its own line has scrolled away.
    @State private var pin: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let opensWith = 20
    private var lineHeight: CGFloat { steps.first?.activity?.desktopHistoryApp == nil ? 30 : Theme.Render.historyHeight }

    /// Where the open fold sits in the view: how far to pin its line, and whether it has gone
    /// past the top. Closed, it reports nothing, so scrolling costs it nothing.
    private struct Place: Equatable {
        var pin: CGFloat = 0
        var passed = false
    }

    private var desktop: Bool { steps.first?.activity?.desktopHistoryApp != nil }
    private var activities: [Activity] { steps.compactMap(\.activity) }

    /// What the line says it is doing now: the command itself while one runs, the step otherwise.
    private var doing: String? {
        guard isLive, let step = activities.last(where: { $0.status == .running }) else { return nil }
        return switch step.kind {
        case .command: model.localWorkspace(for: agentID).map { Activity.command(step.subject, shownIn: $0.root) } ?? step.subject
        case .web: step.subject
        default: step.present
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            line { open.toggle() }

            if open {
                VStack(alignment: .leading, spacing: desktop ? 6 : 2) {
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
                // Under the line's words, with a rule down from its check: they belong to it.
                .padding(.leading, desktop ? Theme.Render.historyIcon : 24)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Theme.hairlineStrong).frame(width: 1)
                        .padding(.leading, desktop ? Theme.Render.inset : 11.5)
                }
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
        .onGeometryChange(for: Place.self) { [open, lineHeight = lineHeight] proxy in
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
        .task {
            // Once the conversation has settled, as when a person opens it.
            guard startsOpen else { return }
            try? await Task.sleep(for: .milliseconds(400))
            open = true
        }
        .animation(reduceMotion ? nil : Theme.settle, value: open)
        .animation(Theme.quick, value: isLive)
    }

    /// The fold's one line: in its place it opens and closes; pinned, it closes.
    @ViewBuilder
    private func line(_ action: @escaping () -> Void) -> some View {
        if let app = steps.first?.activity?.desktopHistoryApp {
            let reads = steps.filter { $0.activity?.kind == .lookAt }.count
            let actions = steps.count - reads
            let counts = [
                reads == 0 ? nil : reads == 1 ? "1 read" : "\(reads) reads",
                actions == 0 ? nil : actions == 1 ? "1 action" : "\(actions) actions",
            ].compactMap { $0 }.joined(separator: " · ")
            DesktopHistoryRow(title: app, icon: "macwindow", detail: counts, grouped: true, open: open, toggle: action)
        } else {
            standardLine(action)
        }
    }

    private func standardLine(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                ZStack {
                    if isLive {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .font(Theme.Glyph.stepDone)
                            .foregroundStyle(Theme.tertiary)
                    }
                }
                .frame(width: Theme.Render.stepIcon, height: 16)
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
                // Failed, then fixed by a retry: worth a word, not a red block.
                let retried = activities.count { $0.status == .failed }
                if retried > 0 {
                    Text("\(retried) retried").font(Theme.meta).foregroundStyle(Theme.tertiary)
                }
                Image(systemName: "chevron.right")
                    .font(Theme.Glyph.rowChevron)
                    .foregroundStyle(Theme.tertiary)
                    .rotationEffect(.degrees(open ? 90 : 0))
                now
            }
            .padding(.leading, Theme.Render.stepInset)
            .padding(.trailing, 8)
            .frame(height: lineHeight)
            .background(Theme.hover.shown(when: hovering), in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.quiet)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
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
