import MusterCore
import SwiftUI

/// Shown above the composer when this teammate's provider has no key yet.
/// The teammate's brain has no key yet: paste it right here, checked at once, or go to Settings.
/// A call with this teammate: its face, how loud the person is, what the call is doing, and the
/// voice settings, mute and hang up. Nothing when there is no call here.
struct CallBar: View {
    @Environment(AppModel.self) private var model
    let agent: Agent

    var body: some View {
        if let call = model.call, call.agentID == agent.id {
            HStack(spacing: 10) {
                AgentAvatar(agent: agent, size: 28, mood: call.phase == .listening ? .idle : .working)
                LevelBars(tint: Theme.tint(agent.tint), live: call.phase == .listening && !call.muted)
                Text(call.status)
                    .font(Theme.rowDetail.weight(.medium))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 70, alignment: .leading)
                CallControl(symbol: "gearshape", help: "Voice settings") {
                    NotificationCenter.default.post(name: .musterShowSettings, object: nil, userInfo: ["tab": SettingsView.Tab.general.rawValue])
                }
                CallControl(symbol: call.muted ? "mic.slash" : "mic", help: call.muted ? "Unmute" : "Mute") {
                    model.toggleCallMute()
                }
                Button { model.endCall() } label: {
                    Image(systemName: "xmark")
                        .font(Theme.Glyph.endCall)
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(Theme.danger, in: Circle())
                }
                .buttonStyle(PressableStyle())
                .clickable()
                .help("End the call")
                .keyboardShortcut(.cancelAction)
            }
            .padding(.leading, 10)
            .padding(.trailing, 6)
            .frame(height: 44)
            .background(Theme.raised, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairlineStrong, lineWidth: 1))
            .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
            .transition(.opacity.combined(with: .offset(y: -8)))
        }
    }
}

/// The person's voice as a row of bars in the teammate's color; still while it does not listen.
private struct LevelBars: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tint: Color
    let live: Bool
    static let count = 12
    static let shape: [Double] = [0.35, 0.6, 0.9, 0.55, 1, 0.7, 0.85, 0.45, 0.95, 0.6, 0.4, 0.25]

    var body: some View {
        let level = live ? model.callLevel : 0
        HStack(spacing: 2.5) {
            ForEach(0..<Self.count, id: \.self) { index in
                // Uneven heights that rise with the level: it reads as a voice, not a meter.
                let shape = Self.shape[index % Self.shape.count]
                Capsule()
                    .fill(tint.opacity(live ? 1 : 0.45))
                    .frame(width: 2.5, height: 4 + 16 * level * shape)
            }
        }
        .frame(height: 22)
        .animation(reduceMotion ? nil : Theme.quick, value: level)
        .accessibilityHidden(true)
    }
}

private struct CallControl: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Theme.Glyph.callButton)
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .frame(width: 32, height: 32)
                .background(Theme.hover.shown(when: hovering), in: Circle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help(help)
        .accessibilityLabel(help)
    }
}
