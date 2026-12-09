import MusterCore
import SwiftUI

/// The words, and a play button. Stopping is the same button while it speaks.
struct VoiceNoteCard: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let note: VoiceNote
    @State private var showsWords = false

    private var speaking: Bool { model.speakingMessageID == message.id }

    /// About how long the note takes to say: speech runs near two and a half words a second.
    private var length: String {
        let words = note.text.split(whereSeparator: \.isWhitespace).count
        let seconds = max(1, Int((Double(words) / 2.5).rounded()))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button {
                    model.playVoiceNote(message.id)
                } label: {
                    Image(systemName: speaking ? "stop.fill" : "play.fill")
                        .font(Theme.Glyph.voiceNote)
                        .foregroundStyle(Theme.userText)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 32, height: 32)
                        .background(Theme.userBubble, in: Circle())
                }
                .buttonStyle(PressableStyle())
                .clickable()
                .accessibilityLabel(speaking ? "Stop" : "Play")

                VoiceWave(seed: note.text, playing: speaking)
                    .frame(width: 190, height: 30)

                Text(length)
                    .font(Theme.meta)
                    .foregroundStyle(Theme.tertiary)
                    .monospacedDigit()
            }
            if showsWords {
                Text(note.text)
                    .font(Theme.body)
                    .foregroundStyle(Theme.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity.combined(with: .offset(y: -4)))
            }
            HStack(spacing: 10) {
                Button(showsWords ? "Hide transcript" : "Transcript") { showsWords.toggle() }
                    .buttonStyle(TextLinkStyle(color: Theme.secondary))
                Text(model.voiceCaption)
                    .font(Theme.meta)
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(.leading, 2)
        }
        .padding(12)
        // Hugs the wave until the words are shown, then reads at a comfortable width.
        .frame(maxWidth: showsWords ? 460 : nil, alignment: .leading)
        .fixedSize(horizontal: !showsWords, vertical: false)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .animation(Theme.settle, value: showsWords)
    }
}

/// A voice note drawn as its sound: rounded bars whose heights come from its words, so each note
/// has its own shape. While it plays a wave runs through them; at rest they hold still.
struct VoiceWave: View {
    let seed: String
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let bars = 34

    /// Heights between 0.2 and 1, the same every time for the same words.
    private var shape: [Double] {
        var state = UInt64(5381)
        for scalar in seed.unicodeScalars { state = state &* 33 &+ UInt64(scalar.value) }
        return (0..<Self.bars).map { index in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let noise = Double((state >> 33) % 1000) / 1000
            // Louder in the middle of a sentence, softer at its ends, like speech.
            let envelope = 0.55 + 0.45 * sin(Double(index) / Double(Self.bars - 1) * .pi)
            return max(0.2, min(1, noise * envelope + 0.15))
        }
    }

    var body: some View {
        let heights = shape
        if !playing || reduceMotion {
            draw(heights, time: nil)
        } else if LayerMotion.drawnInstead {
            draw(heights, time: Date.now.timeIntervalSinceReferenceDate)
        } else {
            // Moved by Core Animation, never a SwiftUI timeline (ADR 0050).
            LiveVoiceWave(heights: heights, color: Theme.text)
                .accessibilityHidden(true)
        }
    }

    private func draw(_ heights: [Double], time: Double?) -> some View {
        Canvas { canvas, size in
            let step = size.width / Double(heights.count)
            let width = max(2, step * 0.55)
            for (index, base) in heights.enumerated() {
                var height = base
                if let time {
                    // A wave travelling left to right, so the note looks spoken.
                    height = base * VoiceWaveView.level(time * VoiceWaveView.speed - Double(index) * VoiceWaveView.lag)
                }
                let barHeight = max(width, height * size.height)
                let rect = CGRect(x: Double(index) * step + (step - width) / 2, y: (size.height - barHeight) / 2,
                                  width: width, height: barHeight)
                canvas.fill(Path(roundedRect: rect, cornerRadius: width / 2),
                            with: .color(time == nil ? Theme.secondary : Theme.text))
            }
        }
        .accessibilityHidden(true)
    }
}
