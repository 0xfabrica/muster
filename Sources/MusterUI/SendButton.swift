import SwiftUI

/// One circle that swaps its icon between send and stop, never resizing.
struct SendButton: View {
    enum Mode { case send, stop, dictate }
    let mode: Mode
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                glyph(.send) { Image(systemName: "arrow.up").font(Theme.Glyph.send) }
                glyph(.stop) { RoundedRectangle(cornerRadius: 2, style: .continuous).frame(width: 9, height: 9) }
                glyph(.dictate) { Image(systemName: "mic.fill").font(Theme.Glyph.dictate) }
            }
            .foregroundStyle(Theme.userText)
            .frame(width: 28, height: 28)
            .background(Theme.userBubble.opacity(enabled ? 1 : 0.18), in: Circle())
            .frame(width: 34, height: 34)
            .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .disabled(!enabled)
        .keyboardShortcut(mode == .stop ? KeyboardShortcut(".", modifiers: .command) : nil)
        .animation(.spring(response: 0.3, dampingFraction: 1), value: mode)
        .animation(Theme.quick, value: enabled)
        .help(help)
        .accessibilityLabel(help)
    }

    private var help: String {
        switch mode {
        case .send: "Send (↩)"
        case .stop: "Stop (⌘.)"
        case .dictate: "Dictate"
        }
    }

    /// One of the three glyphs, morphing in and out without moving the circle.
    private func glyph<Content: View>(_ shown: Mode, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .opacity(mode == shown ? 1 : 0)
            .scaleEffect(mode == shown ? 1 : 0.25)
            .blur(radius: mode == shown ? 0 : 4)
    }
}
