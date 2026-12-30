import AppKit
import SwiftUI

/// Three dots breathing in turn while the first words are on their way.
struct TypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Since when the model has been reasoning, if it is: then the dots say so, with the seconds.
    var thinkingSince: Date?
    /// What it is doing now ("Reading GuestChat.tsx"), when a step runs.
    var doing: String?

    var body: some View {
        HStack(spacing: 8) {
            // Core Animation pulses them, so a frame never touches the conversation (ADR 0037).
            PulsingDots(color: Theme.secondary, diameter: 5, step: 9, floor: 0.3, moving: !reduceMotion, still: 0.6)
            .frame(width: 23, height: 18)
            if let thinkingSince {
                // Seconds change once a second, not every frame.
                TimelineView(.periodic(from: thinkingSince, by: 1)) { context in
                    ShimmerText(text: "Thinking · \(max(0, Int(context.date.timeIntervalSince(thinkingSince)))) s")
                        .monospacedDigit()
                }
            } else if let doing {
                // Each new step slides in over the last, so the line reads as one thing at work.
                ShimmerText(text: doing)
                    .id(doing)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 4)), removal: .opacity))
            }
        }
        .frame(height: 18)
        .animation(reduceMotion ? nil : Theme.settle, value: doing)
        .accessibilityLabel(thinkingSince != nil ? "Thinking" : doing ?? "Writing")
    }
}

/// A line of status with a soft light passing across it, left to right, while the work goes
/// on. Only this line redraws; with Reduce Motion it stays still.
struct ShimmerText: View {
    let text: String
    var font: NSFont = Theme.shimmerNS
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Core Animation moves the light (`ShimmerLabel`), so a frame never redraws the window.
        ShimmerLabel(text: text, font: font, base: reduceMotion ? Theme.secondary : Theme.tertiary,
                     light: Theme.text, moving: !reduceMotion)
            .accessibilityElement()
            .accessibilityLabel(text)
    }
}

/// What a model reasoned before it answered, folded into one quiet line ("Thought for 4 s"); a
/// click opens it, scrolling on its own when it is long. Open while it is still thinking, it
/// grows as the reasoning comes in.
struct ReasoningDisclosure: View {
    let text: String
    let seconds: Double?
    /// Since when it has been thinking, while it still is: this is then the one line that says so.
    var since: Date?
    @State private var open = false
    @State private var hovering = false

    private var title: String {
        guard let seconds else { return "Thought" }
        return seconds < 1 ? "Thought for a moment" : "Thought for \(Int(seconds.rounded())) s"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                open.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "brain")
                        .font(Theme.Glyph.fold)
                        .frame(width: Theme.Render.stepIcon)
                    if let since {
                        // Seconds change once a second, not every frame.
                        TimelineView(.periodic(from: since, by: 1)) { context in
                            ShimmerText(text: "Thinking · \(max(0, Int(context.date.timeIntervalSince(since)))) s")
                                .monospacedDigit()
                        }
                    } else {
                        Text(title)
                    }
                    Image(systemName: "chevron.right")
                        .font(Theme.Glyph.foldChevron)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .font(Theme.foldLabel)
                .foregroundStyle(hovering ? Theme.secondary : Theme.tertiary)
                .padding(.horizontal, Theme.Render.stepInset)
                .frame(height: 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.quiet)
            .onHover { hovering = $0 }
            .help(open ? "Hide the reasoning" : "Show how it reasoned")

            if open {
                ScrollView {
                    Text(text.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(Theme.statusLine)
                        .foregroundStyle(Theme.secondary)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 1.5).fill(Theme.hairlineStrong).frame(width: 3)
                        }
                }
                .frame(maxHeight: 260)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .frame(maxWidth: Theme.cardWidth, alignment: .leading)
        .animation(Theme.settle, value: open)
    }
}
