import SwiftUI

/// Where the pointer is inside one block (a sidebar row, a conversation), so the avatars in that
/// block can look at it. Nil when it is outside. Each block has its own; the nearest one wins.
@MainActor @Observable
final class Pointer {
    static let space = "gazeBlock"
    var location: CGPoint?
    /// Bumped on every move, so a leave only counts if nothing came after it.
    @ObservationIgnored private var moves = 0

    func moved(to point: CGPoint) {
        moves += 1
        // Quantize micro-movements (< 2.5 pt) so subpixel hover events don't spam SwiftUI / CA transactions.
        if let prev = location, hypot(point.x - prev.x, point.y - prev.y) < 2.5 { return }
        location = point
    }

    /// The window can report a leave for an instant while the pointer crosses between controls.
    /// It only counts once the pointer has stayed away a moment.
    func left() {
        let seen = moves
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, self.moves == seen else { return }
            self.location = nil
        }
    }
}

private struct PointerKey: EnvironmentKey {
    static let defaultValue: Pointer? = nil
}

extension EnvironmentValues {
    var pointer: Pointer? {
        get { self[PointerKey.self] }
        set { self[PointerKey.self] = newValue }
    }
}

extension View {
    /// Makes this view a block the avatars inside it watch the pointer in.
    func gazeBlock() -> some View {
        modifier(GazeBlock())
    }

    /// Follows the pointer over this view and hands it to every avatar inside.
    func tracksPointer(_ pointer: Pointer) -> some View {
        self
            .coordinateSpace(.named(Pointer.space))
            .onContinuousHover(coordinateSpace: .named(Pointer.space)) { phase in
                switch phase {
                case let .active(location): pointer.moved(to: location)
                case .ended: pointer.left()
                }
            }
            .environment(\.pointer, pointer)
    }
}

private struct GazeBlock: ViewModifier {
    @State private var pointer = Pointer()

    func body(content: Content) -> some View {
        content.tracksPointer(pointer)
    }
}
