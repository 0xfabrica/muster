import MusterCore
import SwiftUI

/// Sections of tiles scrolling under the search field.
struct TileGrid<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) { content }
                .padding(.horizontal, 28)
                .padding(.top, 18)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
    }
}

/// A titled section of tiles in two columns.
struct GridSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        // 8 here plus the 2 each tile keeps above itself.
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(Theme.title)
                .foregroundStyle(Theme.text)
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 16, alignment: .top),
                    GridItem(.flexible(), spacing: 16, alignment: .top),
                ],
                alignment: .leading, spacing: 0
            ) {
                content
            }
        }
    }
}

/// "Used by Lead", "Used by 3 teammates", or a nudge when nobody has it yet.
func usedBy(_ users: [Agent]) -> String {
    switch users.count {
    case 0: "No teammate uses it yet"
    case 1: "Used by \(users[0].name)"
    default: "Used by \(users.count) teammates"
    }
}

// MARK: - Connectors

/// The shared shape of a tile: an icon, two lines, and one control on the right. Fixed height,
/// so a tile never grows when its status line changes.
struct Tile<Icon: View, Detail: View, Trailing: View>: View {
    let title: String
    var dimmed = false
    var interactive = true
    @ViewBuilder let icon: Icon
    @ViewBuilder let detail: Detail
    @ViewBuilder let trailing: Trailing
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            // 40 pt icon with 10 pt corners, 4 pt inside a tile with 14 pt corners: concentric.
            icon

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.rowTitle)
                    .foregroundStyle(dimmed ? Theme.secondary : Theme.text)
                    .lineLimit(1)
                detail
            }

            Spacer(minLength: 8)
            trailing
        }
        .padding(4)
        .padding(.trailing, 4)
        .frame(height: 56)
        .background(
            Theme.tileHover.shown(when: hovering && interactive),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        // The gap between rows belongs to the tiles: with a dead strip there, the highlight and
        // the pointing hand blinked off at every row the pointer crossed.
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onHover { hovering = interactive && $0 }
        // On at once, off with a short fade, so there is always a lit row under a moving pointer.
        .animation(hovering ? nil : Theme.quick, value: hovering)
    }
}

struct AddedLabel: View {
    var text = "Added"

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark")
                .font(Theme.Glyph.selected)
                .foregroundStyle(Theme.tint(.sage))
            Text(text)
        }
        .font(Theme.control)
        .foregroundStyle(Theme.secondary)
        .frame(minWidth: 56, minHeight: 28)
    }
}

/// The quiet capsule on the right of a tile. Drawn by the tile's button, so the whole row is the target.
struct PillLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Theme.control)
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 12)
            .frame(minWidth: 56, minHeight: 28)
            .background(Theme.raised, in: Capsule())
    }
}

/// A search field in a capsule, for sheets that list things.
struct SearchCapsule: View {
    @Binding var text: String
    let prompt: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(Theme.Glyph.search)
                .foregroundStyle(Theme.tertiary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(Theme.body)
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(Theme.raised, in: Capsule())
    }
}

// MARK: - Skills
