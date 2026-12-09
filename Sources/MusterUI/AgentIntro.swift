import MusterCore
import SwiftUI

struct AgentIntro: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    /// Puts a starter in the composer, for the person to change or send.
    let onPick: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Set on appear: the face arrives first, then the words, then the starters, one after another.
    @State private var shown = false
    @State private var showsMemory = false
    @State private var hoveringMemories = false

    private var activeMemoryCount: Int {
        model.memories(of: agent.id).count + model.crewMemories.count
    }

    /// Each step a beat after the one before, rising a few points as it fades in.
    private func arrive(_ step: Int) -> some ViewModifier {
        Arrival(shown: shown || reduceMotion, delay: Double(step) * 0.06)
    }

    /// Three ways in that work for any teammate: what it does, what to keep, what to repeat.
    private var starters: [String] {
        [
            "What can you do for me?",
            "Remember that I prefer short answers.",
            "Every weekday at 9, tell me what needs me.",
        ]
    }

    var body: some View {
        VStack(spacing: 10) {
            AgentAvatar(agent: agent, size: 72)
                .scaleEffect(shown || reduceMotion ? 1 : 0.7)
                .opacity(shown || reduceMotion ? 1 : 0)
                .animation(.spring(response: 0.45, dampingFraction: 0.7), value: shown)
            Text(agent.name)
                .font(Theme.display)
                .foregroundStyle(Theme.text)
                .modifier(arrive(1))
            if !agent.role.isEmpty {
                Text(agent.role)
                    .font(Theme.body)
                    .foregroundStyle(Theme.secondary)
                    .modifier(arrive(2))
            }
            Text("Message \(agent.name) the way you would a teammate.")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.tertiary)
                .padding(.top, 6)
                .modifier(arrive(3))
            if activeMemoryCount > 0 {
                Button { showsMemory = true } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "bookmark.fill")
                            .font(Theme.Glyph.smallButton)
                        Text(activeMemoryCount == 1 ? "1 memory active" : "\(activeMemoryCount) memories active")
                            .font(Theme.smallDetail)
                    }
                    .foregroundStyle(hoveringMemories ? Theme.text : Theme.secondary)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(hoveringMemories ? Theme.hover : Theme.raised, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                }
                .buttonStyle(PressableStyle())
                .onHover { hoveringMemories = $0 }
                .animation(Theme.quick, value: hoveringMemories)
                .clickable()
                .help("Memories stay active even in a fresh conversation. Click to view or edit.")
                .padding(.top, 2)
                .modifier(arrive(3))
            }
            VStack(spacing: 6) {
                ForEach(Array(starters.enumerated()), id: \.element) { index, starter in
                    StarterButton(text: starter) { onPick(starter) }
                        .modifier(arrive(4 + index))
                }
            }
            .padding(.top, 14)
        }
        .multilineTextAlignment(.center)
        .padding(.bottom, 40)
        .onAppear { shown = true }
        .sheet(isPresented: $showsMemory) { MemorySheet(agent: agent) }
    }
}

/// One way to start a conversation: fills the composer, sends nothing.
private struct StarterButton: View {
    let text: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(Theme.rowDetail)
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous)
                        .fill(hovering ? Theme.hover : Theme.canvas)
                        .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .help("Write this in the message field")
    }
}
