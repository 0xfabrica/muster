import MusterCore
import SwiftUI

/// The app icon, drawn from the same characters as the avatars. Rendered to PNG by MusterSnapshot.
/// Follows the macOS grid: a 824 pt rounded square centered on a 1024 pt canvas.
public struct AppIconView: View {
    let dark: Bool

    public init(dark: Bool = false) {
        self.dark = dark
    }

    public var body: some View {
        let tile = RoundedRectangle(cornerRadius: 185, style: .continuous)
        ZStack {
            tile
                .fill(dark ? Color(white: 0.09) : Color(red: 0.965, green: 0.96, blue: 0.945))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.22), radius: 14, y: 8)

            // Three of the crew, peeking up from the bottom edge, looking at you.
            Canvas { context, _ in
                let crew: [(Look, Color, CGRect, CGPoint)] = [
                    (.bloom, Theme.avatarColor(.sage, finish: .flat), CGRect(x: 10, y: 220, width: 420, height: 420), CGPoint(x: 0.22, y: -0.35)),
                    (.star, Theme.avatarColor(.iris, finish: .flat), CGRect(x: 415, y: 214, width: 420, height: 420), CGPoint(x: -0.45, y: -0.55)),
                    (.pebble, Theme.avatarColor(.amber, finish: .flat), CGRect(x: 170, y: 430, width: 490, height: 490), CGPoint(x: 0, y: -0.7)),
                ]
                for (look, color, rect, gaze) in crew {
                    Character.draw(
                        look: look, color: color, in: rect,
                        face: Character.Face(openness: 1, look: gaze), context: &context
                    )
                }
            }
            .frame(width: 824, height: 824)
            .clipShape(tile)
        }
        .frame(width: 1024, height: 1024)
        .environment(\.colorScheme, dark ? .dark : .light)
    }
}

/// Every look in every color, for design review.
public struct CharacterGallery: View {
    public init() {}

    /// A bell, a tent with a door, a lantern drawn with arcs and a leaf drawn with quadratics.
    static let imported: [CustomLook] = [
        CustomLook(name: "Bell", path: "M50 8 C30 8 22 26 22 46 V70 L12 84 H88 L78 70 V46 C78 26 70 8 50 8 Z", eyeY: 48),
        CustomLook(name: "Tent", path: "M50 10 L90 86 H10 Z", eyeY: 60, eyeSpacing: 12),
        CustomLook(name: "Lantern", path: "M30 20 H70 A20 20 0 0 1 90 40 V70 A20 20 0 0 1 70 90 H30 A20 20 0 0 1 10 70 V40 A20 20 0 0 1 30 20 Z", eyeY: 52),
        CustomLook(name: "Leaf", path: "M12 88 Q12 12 88 12 Q88 88 12 88 Z", eyeX: 52, eyeY: 50, eyeSpacing: 12, eyeScale: 0.9),
    ]

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(Array(Look.allCases.enumerated()), id: \.element) { row, look in
                HStack(spacing: 18) {
                    ForEach(Array(Tint.allCases.prefix(6).enumerated()), id: \.element) { column, tint in
                        let agent = Agent(
                            name: "", providerID: UUID(), model: "", tint: tint, look: look
                        )
                        AgentAvatar(
                            agent: agent, size: 72,
                            mood: column == 4 ? .worried : column == 1 ? .happy : .idle,
                            gaze: CGPoint(x: [-0.6, 0, 0.6][(row + column) % 3], y: 0)
                        )
                    }
                }
            }
            // All 12 eye styles in Plush and Flat finishes.
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    ForEach(Array(EyeStyle.allCases.prefix(6)), id: \.self) { style in
                        AgentAvatar(
                            agent: Agent(name: "", providerID: UUID(), model: "", tint: .rose, look: .pebble, eyeStyle: style, avatarFinish: .plush),
                            size: 64, gaze: .zero
                        )
                    }
                }
                HStack(spacing: 14) {
                    ForEach(Array(EyeStyle.allCases.dropFirst(6)), id: \.self) { style in
                        AgentAvatar(
                            agent: Agent(name: "", providerID: UUID(), model: "", tint: .rose, look: .pebble, eyeStyle: style, avatarFinish: .plush),
                            size: 64, gaze: .zero
                        )
                    }
                }
                HStack(spacing: 14) {
                    ForEach(Array(EyeStyle.allCases.prefix(6)), id: \.self) { style in
                        AgentAvatar(
                            agent: Agent(name: "", providerID: UUID(), model: "", tint: .sky, look: .cat, eyeStyle: style, avatarFinish: .flat),
                            size: 64, gaze: .zero
                        )
                    }
                }
                HStack(spacing: 14) {
                    ForEach(Array(EyeStyle.allCases.dropFirst(6)), id: \.self) { style in
                        AgentAvatar(
                            agent: Agent(name: "", providerID: UUID(), model: "", tint: .sky, look: .cat, eyeStyle: style, avatarFinish: .flat),
                            size: 64, gaze: .zero
                        )
                    }
                }
            }
            // Imported shapes, drawn with the same fur and eyes. Our own samples, in the open format.
            HStack(spacing: 18) {
                ForEach(Array(Self.imported.enumerated()), id: \.offset) { index, look in
                    AgentAvatar(
                        agent: Agent(name: "", providerID: UUID(), model: "", tint: Tint.allCases[index % Tint.allCases.count], customLook: look),
                        size: 72, gaze: .zero
                    )
                }
            }
            HStack(spacing: 14) {
                ForEach([44, 38, 26, 20], id: \.self) { size in
                    AgentAvatar(agent: Agent(name: "", providerID: UUID(), model: "", tint: .amber), size: CGFloat(size))
                }
            }
        }
        .padding(28)
        .background(Theme.canvas)
    }
}
