import MusterCore
import SwiftUI

/// Inline text that may hold @mentions. A mention under the pointer gets a soft wash of its
/// teammate's color and the pointing hand, and resting on it shows the teammate's card. Text
/// without a mention is a plain `Text` and watches nothing. macOS 15 and later; on 14 mentions
/// stay links to the teammate's chat.
struct MentionText: View {
    let string: AttributedString

    init(_ string: AttributedString) {
        self.string = string
    }

    var body: some View {
        if #available(macOS 15, *), string.runs.contains(where: { MentionText.isMention($0.link) }) {
            HoverableMentions(string: string)
        } else if #available(macOS 15, *), string.runs.contains(where: { $0.link != nil }) {
            HoverableLinks(string: string)
        } else if string.runs.contains(where: { $0.link != nil }) {
            LinkedText(string: string)
        } else {
            Text(string)
        }
    }

    static func isMention(_ link: URL?) -> Bool {
        link.flatMap(TeammateLink.teammate(in:)) != nil
    }
}

/// A linked paragraph advertises its action on hover instead of leaving the insertion cursor.
private struct LinkedText: View {
    let string: AttributedString
    @State private var hovering = false

    var body: some View {
        Text(string)
            .clickable()
            .background(Theme.fileLink.opacity(hovering ? Theme.hoverLift : 0), in: RoundedRectangle(cornerRadius: Theme.mentionRadius))
            .onHover { hovering = $0 }
            .animation(Theme.quick, value: hovering)
    }
}

@available(macOS 15, *)
private struct LinkMark: TextAttribute {
    let index: Int
}

/// Tracks the linked run itself, so plain words beside a blue link keep the text cursor.
@available(macOS 15, *)
private struct HoverableLinks: View {
    let string: AttributedString
    @State private var measured = MeasuredText()
    @State private var hovered: Int?

    var body: some View {
        Group {
            if hovered == nil {
                markedText
                    .textRenderer(LinkWash(hovered: nil))
                    .textSelection(.enabled)
            } else {
                markedText
                    .textRenderer(LinkWash(hovered: hovered))
                    .textSelection(.disabled)
            }
        }
        .pointerStyle(hovered == nil ? nil : .link)
        .onPreferenceChange(Text.LayoutKey.self) { layouts in
            MainActor.assumeIsolated { measured.layout = layouts.first?.layout }
        }
        .onContinuousHover { phase in
            switch phase {
            case let .active(point): hovered = linkAt(point)
            case .ended: hovered = nil
            }
        }
    }

    private var markedText: Text {
        var result = Text(verbatim: "")
        var index = 0
        for run in string.runs {
            let piece = Text(AttributedString(string[run.range]))
            if run.link != nil {
                result = Text("\(result)\(piece.customAttribute(LinkMark(index: index)))")
                index += 1
            } else {
                result = Text("\(result)\(piece)")
            }
        }
        return result
    }

    private func linkAt(_ point: CGPoint) -> Int? {
        guard let layout = measured.layout else { return nil }
        for line in layout {
            for run in line where run.typographicBounds.rect.contains(point) {
                return run[LinkMark.self]?.index
            }
        }
        return nil
    }
}

/// Marks the runs of one mention, so the renderer can find every piece of it, wrapped or not.
@available(macOS 15, *)
private struct MentionMark: TextAttribute {
    let index: Int
    let teammate: UUID
    let tint: Color
    /// The room left where the @ was, which the teammate's face fills.
    var face = false
}

/// Mentions you can feel: the one under the pointer is washed in its color, and resting on it, or
/// clicking it, opens that teammate's card in place. The card stays while the pointer is on it.
@available(macOS 15, *)
private struct HoverableMentions: View {
    let string: AttributedString
    /// The text as laid out, for finding the mention under the pointer. Kept out of the view's
    /// state: it comes again with every layout of the window, and as state each one redrew this
    /// paragraph and its faces, so a reply streaming anywhere redrew every mention on screen.
    @State private var measured = MeasuredText()
    /// Where the faces sit: state, but changed only when they move.
    @State private var spots: [MentionFaces.Spot] = []
    @State private var hovered: Int?
    /// The mention whose card is open, and where it sits in the text.
    @State private var card: (index: Int, teammate: UUID, rect: CGRect)?
    @State private var inCard = false
    @State private var inText = false
    @State private var pending: Task<Void, Never>?

    private var hasOtherLinks: Bool {
        string.runs.contains { $0.link != nil && !MentionText.isMention($0.link) }
    }

    var body: some View {
        washed
            .pointerStyle(hovered == nil && !hasOtherLinks ? nil : .link)
            .background(Theme.fileLink.opacity(inText && hasOtherLinks ? Theme.hoverLift : 0), in: RoundedRectangle(cornerRadius: Theme.mentionRadius))
            .onHover { inText = $0 }
            .overlay(alignment: .topLeading) {
                if !spots.isEmpty { MentionFaces(spots: spots) }
            }
            .onPreferenceChange(Text.LayoutKey.self) { layouts in
                MainActor.assumeIsolated {
                    let layout = layouts.first?.layout
                    measured.layout = layout
                    let placed = layout.map(MentionFaces.spots(in:)) ?? []
                    if placed != spots { spots = placed }
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case let .active(point): hover(mentionAt(point))
                case .ended: hover(nil)
                }
            }
            .pointerStyle(hovered == nil ? nil : .link)
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                if let index = mentionAt(tap.location) { openCard(index) }
            })
            .popover(isPresented: Binding(get: { card != nil }, set: { if !$0 { closeCard() } }),
                     attachmentAnchor: .rect(.rect(card?.rect ?? .zero)), arrowEdge: .top) {
                if let card {
                    TeammateCard(id: card.teammate) { closeCard() }
                        .onHover { inside in
                            inCard = inside
                            if !inside { scheduleClose() }
                        }
                }
            }
    }

    /// Selectable text is drawn by AppKit and skips the renderer, so the paragraph gives up
    /// selection only while a mention is under the pointer or its card is open.
    @ViewBuilder
    private var washed: some View {
        if let lit = hovered ?? card?.index {
            text
                .textRenderer(MentionWash(hovered: lit))
                .textSelection(.disabled)
        } else {
            text
        }
    }

    /// The string as one `Text`, each mention carrying its mark. The link comes off: a click
    /// opens the card here instead of leaving for another chat. The @ gives way to room for the
    /// teammate's face, drawn over it, so the text stays selectable and the face is not a glyph.
    private var text: Text {
        var result = Text(verbatim: "")
        var index = 0
        for run in string.runs {
            if let teammate = run.link.flatMap(TeammateLink.teammate(in:)) {
                var piece = AttributedString(string[run.range])
                piece.link = nil
                let mark = MentionMark(index: index, teammate: teammate, tint: run.foregroundColor ?? Theme.text)
                if piece.characters.first == "@" {
                    var room = AttributedString(piece[piece.startIndex..<piece.index(afterCharacter: piece.startIndex)])
                    room.characters.replaceSubrange(room.characters.startIndex..., with: "\u{2003}\u{2009}")
                    piece.removeSubrange(piece.startIndex..<piece.index(afterCharacter: piece.startIndex))
                    var faceMark = mark
                    faceMark.face = true
                    result = Text("\(result)\(Text(room).customAttribute(faceMark))")
                }
                result = Text("\(result)\(Text(piece).customAttribute(mark))")
                index += 1
            } else {
                result = Text("\(result)\(Text(AttributedString(string[run.range])))")
            }
        }
        return result
    }

    private func mentionAt(_ point: CGPoint) -> Int? {
        guard let layout = measured.layout else { return nil }
        for line in layout {
            for run in line where run.typographicBounds.rect.contains(point) {
                return run[MentionMark.self]?.index
            }
        }
        return nil
    }

    /// Only a change of mention redraws; moving inside one does nothing.
    private func hover(_ index: Int?) {
        guard index != hovered else { return }
        hovered = index
        if let index {
            guard card?.index != index else { pending?.cancel(); return }
            pending?.cancel()
            pending = Task { @MainActor in
                try? await Task.sleep(for: Theme.cardDelay)
                if !Task.isCancelled, hovered == index { openCard(index) }
            }
        } else {
            scheduleClose()
        }
    }

    private func openCard(_ index: Int) {
        pending?.cancel()
        guard let layout = measured.layout else { return }
        var rect: CGRect?
        var teammate: UUID?
        for line in layout {
            for run in line {
                guard let mark = run[MentionMark.self], mark.index == index else { continue }
                teammate = mark.teammate
                rect = rect.map { $0.union(run.typographicBounds.rect) } ?? run.typographicBounds.rect
            }
        }
        guard let rect, let teammate else { return }
        card = (index, teammate, rect)
    }

    /// The card goes a moment after the pointer leaves both the mention and the card.
    private func scheduleClose() {
        guard card != nil else { return }
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(for: Theme.hoverLinger)
            if !Task.isCancelled, hovered == nil, !inCard { closeCard() }
        }
    }

    private func closeCard() {
        pending?.cancel()
        card = nil
        inCard = false
    }
}

/// A paragraph's latest layout, held by reference so storing it redraws nothing.
private final class MeasuredText {
    var layout: Text.Layout?
}

/// Each mention's face, where its @ was. Its own view, so only the faces read the crew: a reply
/// streaming in around them draws nothing here.
@available(macOS 15, *)
private struct MentionFaces: View {
    @Environment(AppModel.self) private var model
    let spots: [Spot]

    struct Spot: Equatable {
        let index: Int
        let teammate: UUID
        let center: CGPoint
        let size: CGFloat
    }

    var body: some View {
        ForEach(spots, id: \.index) { spot in
            if let agent = model.agent(spot.teammate) {
                AgentAvatar(agent: agent, size: spot.size)
                    .position(x: spot.center.x, y: spot.center.y)
                    .allowsHitTesting(false)
            }
        }
    }

    static func spots(in layout: Text.Layout) -> [Spot] {
        var spots: [Spot] = []
        for line in layout {
            for run in line {
                guard let mark = run[MentionMark.self], mark.face else { continue }
                let rect = run.typographicBounds.rect
                // Sized to the capital letters beside it, sitting on the same middle.
                let size = min(rect.height * 0.8, 16)
                spots.append(Spot(
                    index: mark.index, teammate: mark.teammate,
                    center: CGPoint(x: rect.minX + size / 2 + 1, y: rect.midY), size: size
                ))
            }
        }
        return spots
    }
}

/// Who a mention names: face, name, role and brain, with what it is doing and a way to its chat.
public struct TeammateCard: View {
    @Environment(AppModel.self) private var model
    let id: UUID
    let onOpen: () -> Void
    @State private var hoveringButton = false

    public init(id: UUID, onOpen: @escaping () -> Void = {}) {
        self.id = id
        self.onOpen = onOpen
    }

    public var body: some View {
        if let agent = model.agent(id) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    AgentAvatar(agent: agent, size: 44, mood: model.isStreaming(id) ? .working : .idle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(agent.name)
                            .font(Theme.bodyEmphasis)
                            .foregroundStyle(Theme.text)
                        if !agent.role.isEmpty {
                            Text(agent.role)
                                .font(Theme.rowDetail)
                                .foregroundStyle(Theme.secondary)
                                .lineLimit(2)
                        }
                    }
                }
                HStack(spacing: 6) {
                    if let brand = model.provider(agent.providerID)?.brand, let mark = BrandImages.menuImage(for: brand, side: 12) {
                        Image(nsImage: mark)
                            .renderingMode(mark.isTemplate ? .template : .original)
                            .foregroundStyle(Theme.secondary)
                    }
                    Text(model.displayModel(for: agent))
                    Text("·")
                    Text(status(agent))
                }
                .font(Theme.smallDetail)
                .foregroundStyle(Theme.secondary)
                Button {
                    UserDefaults.standard.set(true, forKey: "showsTeammatePanel")
                    UserDefaults.standard.set("overview", forKey: "teammatePanelTab")
                    model.selectedAgentID = id
                    onOpen()
                } label: {
                    Label("Message \(agent.name)", systemImage: "bubble.left")
                        .font(Theme.rowDetail.weight(.medium))
                        .foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background(
                            hoveringButton ? Theme.hover : Theme.raised,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(hoveringButton ? Theme.hairlineStrong : Theme.hairline, lineWidth: 1)
                        }
                }
                .buttonStyle(PressableStyle())
                .onHover { hoveringButton = $0 }
                .animation(Theme.quick, value: hoveringButton)
                .clickable()
            }
            .padding(14)
            .frame(width: 256)
            // Reset inherited foreground color: when this popover opens from a white user bubble
            // in dark mode, the parent bubble sets `Theme.mineText` (dark ink), which would make
            // labels and template icons inside the dark popover unreadable.
            .foregroundStyle(Theme.text)
            .environment(\.avatarsStill, true)
        }
    }

    private func status(_ agent: Agent) -> String {
        if model.isWaitingForApproval(agent.id) { return "Waiting for you" }
        if model.isStreaming(agent.id) { return "Working" }
        return "Available"
    }
}

/// Draws the text, with a rounded wash behind each run of the hovered mention.
@available(macOS 15, *)
private struct MentionWash: TextRenderer {
    var hovered: Int?

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        if let hovered {
            for line in layout {
                // The face's room and the name are separate runs: one wash per line covers both.
                var lit: CGRect?
                var tint = Theme.text
                for run in line {
                    guard let mark = run[MentionMark.self], mark.index == hovered else { continue }
                    lit = lit.map { $0.union(run.typographicBounds.rect) } ?? run.typographicBounds.rect
                    tint = mark.tint
                }
                if let lit {
                    context.fill(Path(roundedRect: lit.insetBy(dx: -5, dy: -2), cornerRadius: 6, style: .continuous),
                                 with: .color(tint.opacity(0.12)))
                }
            }
        }
        for line in layout {
            context.draw(line)
        }
    }
}

@available(macOS 15, *)
private struct LinkWash: TextRenderer {
    let hovered: Int?

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        if let hovered {
            for line in layout {
                for run in line where run[LinkMark.self]?.index == hovered {
                    context.fill(
                        Path(roundedRect: run.typographicBounds.rect.insetBy(dx: -2, dy: -1),
                             cornerRadius: Theme.mentionRadius, style: .continuous),
                        with: .color(Theme.fileLink.opacity(Theme.hoverLift))
                    )
                }
            }
        }
        for line in layout { context.draw(line) }
    }
}
