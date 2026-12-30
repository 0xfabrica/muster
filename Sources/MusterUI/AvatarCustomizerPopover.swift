import AppKit
import MusterCore
import SwiftUI

/// Compact popover for styling a teammate's character: Plush vs Flat finish, 12 silhouettes,
/// 12 expressive eye styles, 12 curated tints, shuffle, reset, and custom SVG/JSON import.
struct AvatarCustomizerPopover: View {
    private static let previewID = UUID(uuidString: "00000000-0000-4000-8000-000000000101")!

    @Binding var agent: Agent
    var onChange: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            CustomizerFinishBar(
                finish: agent.resolvedFinish,
                onSelectFinish: selectFinish,
                onReset: resetToDefault,
                onShuffle: shuffleLook
            )

            CustomizerShapeGrid(
                agent: agent,
                previewID: Self.previewID,
                onSelectLook: selectLook,
                onPasteAvatar: pasteAvatar,
                onImportFile: importAvatarFromFile,
                onClearCustom: clearCustomLook
            )

            Rectangle().fill(Theme.hairline).frame(height: 1)

            CustomizerEyesGrid(
                agent: agent,
                previewID: Self.previewID,
                onSelectEyes: selectEyes
            )

            Rectangle().fill(Theme.hairline).frame(height: 1)

            CustomizerColorGrid(
                selection: agent.tint, finish: agent.resolvedFinish,
                onSelectTint: selectTint
            )
        }
        .padding(14)
        .frame(width: 316, alignment: .leading)
        // Preview tiles are static bitmaps (`FurCache` + `FacePictures.stillFace`): zero idle CPU.
        .environment(\.avatarsStill, true)
    }
}

// MARK: - Actions

private extension AvatarCustomizerPopover {
    func selectFinish(_ finish: AvatarFinish) {
        agent.avatarFinish = finish
        onChange?()
    }

    func selectLook(_ look: Look) {
        agent.look = look
        agent.customLook = nil
        onChange?()
    }

    func selectEyes(_ style: EyeStyle) {
        agent.eyeStyle = style
        onChange?()
    }

    func selectTint(_ tint: Tint) {
        agent.tint = tint
        onChange?()
    }

    func clearCustomLook() {
        agent.customLook = nil
        onChange?()
    }

    func resetToDefault() {
        agent.look = Look(matching: agent.tint)
        agent.eyeStyle = .classic
        agent.avatarFinish = nil
        agent.customLook = nil
        onChange?()
    }

    func shuffleLook() {
        agent.look = Look.allCases.randomElement() ?? agent.look
        agent.eyeStyle = EyeStyle.allCases.randomElement() ?? .classic
        agent.tint = Tint.allCases.randomElement() ?? agent.tint
        agent.customLook = nil
        onChange?()
    }

    func pasteAvatar() {
        importAvatar(from: NSPasteboard.general.string(forType: .string).map { Data($0.utf8) })
    }

    func importAvatarFromFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "Choose an avatar saved as JSON: one outline and its eyes."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importAvatar(from: try? Data(contentsOf: url))
    }

    func importAvatar(from data: Data?) {
        guard let data else { return }
        do {
            agent.customLook = try CustomLook.read(data)
            onChange?()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn’t use that avatar"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}

// MARK: - Subviews

private struct CustomizerFinishBar: View {
    let finish: AvatarFinish
    let onSelectFinish: (AvatarFinish) -> Void
    let onReset: () -> Void
    let onShuffle: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text("STYLE")
                .font(Theme.menuSection)
                .foregroundStyle(Theme.tertiary)

            HStack(spacing: 2) {
                ForEach(AvatarFinish.allCases, id: \.self) { option in
                    FinishSegmentButton(
                        title: option.title,
                        selected: finish == option
                    ) {
                        onSelectFinish(option)
                    }
                }
            }
            .padding(2)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))

            Spacer(minLength: 4)

            SmallIconButton(symbol: "arrow.counterclockwise", help: "Reset avatar defaults", action: onReset)
            SmallIconButton(symbol: "shuffle", help: "Shuffle shape, eyes, and color", action: onShuffle)
        }
    }
}

private struct FinishSegmentButton: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.smallButton)
                .foregroundStyle(selected || hovering ? Theme.text : Theme.secondary)
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(
                    (selected ? Theme.selected : Theme.hover).shown(when: selected || hovering),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
    }
}

private struct SmallIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Theme.Glyph.smallButton)
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .frame(width: 26, height: 26)
                .background(hovering ? Theme.hover : Theme.raised, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct CustomizerShapeGrid: View {
    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 6)

    let agent: Agent
    let previewID: UUID
    let onSelectLook: (Look) -> Void
    let onPasteAvatar: () -> Void
    let onImportFile: () -> Void
    let onClearCustom: () -> Void

    @State private var hoveringImport = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("SHAPE")
                    .font(Theme.menuSection)
                    .foregroundStyle(Theme.tertiary)
                Spacer()
                Menu {
                    Button("Paste Avatar JSON", action: onPasteAvatar)
                    Button("Import Avatar File…", action: onImportFile)
                    if agent.customLook != nil {
                        Divider()
                        Button("Use \(agent.look.rawValue.capitalized) Again", action: onClearCustom)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                            .font(Theme.Glyph.smallButton)
                        Text("Import")
                            .font(Theme.caption)
                    }
                    .foregroundStyle(hoveringImport ? Theme.text : Theme.secondary)
                    .padding(.horizontal, 6)
                    .frame(height: 20)
                    .background(Theme.hover.shown(when: hoveringImport), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .menuStyle(.button)
                .buttonStyle(.quiet)
                .menuIndicator(.hidden)
                .fixedSize()
                .onHover { hoveringImport = $0 }
                .animation(Theme.quick, value: hoveringImport)
                .clickable()
                .help("Import a custom character shape in the open avatar format")
            }

            LazyVGrid(columns: Self.columns, spacing: 5) {
                ForEach(Look.allCases, id: \.self) { look in
                    let preview = Agent(
                        id: previewID, name: "", providerID: previewID, model: "",
                        tint: agent.tint, look: look, eyeStyle: agent.resolvedEyeStyle,
                        avatarFinish: agent.avatarFinish
                    )
                    AvatarChoiceTile(
                        preview: preview,
                        size: 28,
                        selected: agent.customLook == nil && agent.look == look,
                        label: look.rawValue.capitalized
                    ) {
                        onSelectLook(look)
                    }
                }
            }
        }
    }
}

private struct CustomizerEyesGrid: View {
    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 5), count: 4)

    let agent: Agent
    let previewID: UUID
    let onSelectEyes: (EyeStyle) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("EYES")
                .font(Theme.menuSection)
                .foregroundStyle(Theme.tertiary)

            LazyVGrid(columns: Self.columns, spacing: 5) {
                ForEach(EyeStyle.allCases, id: \.self) { style in
                    let preview = Agent(
                        id: previewID, name: "", providerID: previewID, model: "",
                        tint: agent.tint, look: agent.look, eyeStyle: style,
                        avatarFinish: agent.resolvedFinish, customLook: agent.customLook
                    )
                    AvatarChoiceTile(
                        preview: preview,
                        size: 32,
                        selected: agent.resolvedEyeStyle == style,
                        label: style.title
                    ) {
                        onSelectEyes(style)
                    }
                }
            }
        }
    }
}

private struct CustomizerColorGrid: View {
    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 6)

    let selection: Tint
    let finish: AvatarFinish
    let onSelectTint: (Tint) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("COLOR")
                .font(Theme.menuSection)
                .foregroundStyle(Theme.tertiary)

            LazyVGrid(columns: Self.columns, spacing: 6) {
                ForEach(Tint.paletteOrder, id: \.self) { tint in
                    CustomizerColorDot(tint: tint, finish: finish, selected: selection == tint) {
                        onSelectTint(tint)
                    }
                }
            }
        }
    }
}

private struct AvatarChoiceTile: View {
    let preview: Agent
    let size: CGFloat
    let selected: Bool
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            AgentAvatar(agent: preview, size: size, gaze: .zero)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    (selected ? Theme.selected : Theme.hover).shown(when: selected || hovering),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.text.opacity(0.28).shown(when: selected), lineWidth: 1)
                )
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct CustomizerColorDot: View {
    let tint: Tint
    let finish: AvatarFinish
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(Theme.avatarColor(tint, finish: finish))
                .frame(width: 18, height: 18)
                .padding(3)
                .overlay(
                    Circle()
                        .strokeBorder(Theme.avatarColor(tint, finish: finish).opacity(selected ? 1 : hovering ? 0.5 : 0), lineWidth: 1.5)
                )
                .frame(maxWidth: .infinity)
                .frame(height: 26)
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help(tint.displayName)
        .accessibilityLabel(tint.displayName)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
