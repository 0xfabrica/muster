import SwiftUI

extension AnyTransition {
    /// A whole place arriving (settings, the library, the crew): it fades in from a touch
    /// smaller, as if brought forward, while the one it replaces fades away.
    static func place(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.985)),
            removal: .opacity
        )
    }

    /// A page inside a place (a tab, another conversation): it rises a few points as it fades in.
    static func subpage(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 6)),
            removal: .opacity
        )
    }

    /// New messages rise a few points into place; exits just fade.
    static var messageArrival: AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 8)),
            removal: .opacity
        )
    }
}

/// Fades in rising a few points, `delay` after its view appears.
struct Arrival: ViewModifier {
    let shown: Bool
    let delay: Double

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 8)
            .animation(Theme.settle.delay(delay), value: shown)
    }
}
