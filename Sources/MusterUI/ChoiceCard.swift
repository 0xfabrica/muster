import AppKit
import MusterCore
import SwiftUI

/// A question a teammate asks with options. One pick answers at once; several wait for Done.
/// Once settled (picked, answered via Other… or typed reply, superseded, or closed), it folds
/// into a compact record that expands on click so the chat stays quiet and scannable.
struct ChoiceCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let message: ChatMessage
    let choice: Choice
    let agentID: UUID
    @State private var selection: Set<Int> = []
    @State private var expandedWhenSettled = false
    @State private var hoveringCompact = false
    @State private var hoveringFull = false
    @State private var writingOther = false
    @State private var otherText = ""
    @State private var lightboxIndex: Int?
    @FocusState private var otherFocused: Bool

    private var settled: Bool { choice.isSettled }

    /// Teammate's own tint so option badges feel tied to who is asking.
    private var accent: Color {
        model.agent(agentID).map { Theme.tint($0.tint) } ?? Theme.reference
    }

    private var resolvedThumbnails: [(preview: MediaPreview, url: URL?)] {
        (choice.images ?? []).prefix(6).map { preview in
            (preview, resolveURL(preview.path))
        }
    }

    /// MusterCore checked each picture when the card was made (an image inside the teammate's
    /// folder) and kept its absolute path; the view only turns it into a URL, with no disk access.
    private func resolveURL(_ path: String) -> URL? {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : nil
    }

    var body: some View {
        Group {
            if settled && !expandedWhenSettled {
                settledStrip
            } else {
                fullCard
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : Theme.settle, value: settled)
        .animation(reduceMotion ? nil : Theme.settle, value: expandedWhenSettled)
        .animation(Theme.quick, value: selection)
        .animation(Theme.quick, value: writingOther)
        .sheet(isPresented: Binding(
            get: { lightboxIndex != nil },
            set: { if !$0 { lightboxIndex = nil } }
        )) {
            if let idx = lightboxIndex {
                ChoiceLightbox(items: resolvedThumbnails, initialIndex: idx) { lightboxIndex = nil }
            }
        }
    }

    /// Compact 1–2 line summary once answered, superseded, or closed. Clicking unfolds the full card.
    private var settledStrip: some View {
        Button {
            expandedWhenSettled = true
        } label: {
            HStack(alignment: .center, spacing: 10) {
                settledGlyph
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(settledStatusTitle)
                            .font(Theme.caption.weight(.medium))
                            .foregroundStyle(settledStatusColor)
                        Text("·")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.tertiary)
                        Text(choice.question)
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                    }
                    if choice.status != .superseded && choice.status != .closed {
                        Text(choice.resolvedLabel)
                            .font(Theme.rowTitle)
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.down")
                    .font(Theme.Glyph.chevron)
                    .foregroundStyle(hoveringCompact ? Theme.secondary : Theme.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: Theme.cardWidth, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(hoveringCompact ? Theme.hover : Theme.raised.opacity(0.75))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .onHover { hoveringCompact = $0 }
        .animation(Theme.quick, value: hoveringCompact)
        .clickable()
        .help("Show all options")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(settledStatusTitle): \(choice.question). \(choice.resolvedLabel)")
    }

    @ViewBuilder
    private var settledGlyph: some View {
        switch choice.status {
        case .superseded:
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.tertiary)
                .frame(width: 20, height: 20)
                .background(Theme.hover, in: Circle())
        case .closed:
            Image(systemName: "minus")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.tertiary)
                .frame(width: 20, height: 20)
                .background(Theme.hover, in: Circle())
        case .answered, nil:
            if let picked = choice.picked, let first = picked.first, first < 26 {
                let label = picked.count == 1
                    ? String(UnicodeScalar(UInt8(65 + first)))
                    : "\(picked.count)"
                Text(label)
                    .font(Theme.marker)
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(accent, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                Image(systemName: "checkmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(accent, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
    }

    private var settledStatusTitle: String {
        switch choice.status {
        case .superseded: "Replaced"
        case .closed: "Closed"
        case .answered, nil: "Answered"
        }
    }

    private var settledStatusColor: Color {
        switch choice.status {
        case .superseded, .closed: Theme.tertiary
        case .answered, nil: Theme.added
        }
    }

    private var fullCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(choice.question)
                        .font(Theme.bodyEmphasis)
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    if let summary = choice.summary, !summary.isEmpty {
                        Text(summary)
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(settled ? settledStatusTitle : choice.multiple ? "Choose all that apply" : "Choose one")
                        .font(Theme.rowDetail)
                        .foregroundStyle(settled ? settledStatusColor : Theme.tertiary)
                }
                Spacer(minLength: 4)
                if settled {
                    Button {
                        expandedWhenSettled = false
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(Theme.Glyph.chevron)
                            .foregroundStyle(Theme.tertiary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .clickable()
                    .help("Collapse")
                } else {
                    Button {
                        model.dismissChoice(message.id, of: agentID)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.tertiary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .opacity(hoveringFull ? 1 : 0)
                    .clickable()
                    .help("Dismiss card")
                }
            }
            // Lines up with the letter badges: 6 pt card inset + 6 pt row inset.
            .padding(.horizontal, 6)
            .padding(.top, 8)
            .padding(.bottom, 10)

            let thumbs = resolvedThumbnails
            if !thumbs.isEmpty {
                ThumbnailStrip(items: thumbs) { idx in lightboxIndex = idx }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 10)
            }

            ForEach(Array(choice.options.enumerated()), id: \.offset) { index, option in
                let optionPreview: URL? = {
                    guard let list = choice.optionImages, list.indices.contains(index), let preview = list[index] else { return nil }
                    return resolveURL(preview.path)
                }()
                OptionRow(
                    letter: index < 26 ? String(UnicodeScalar(UInt8(65 + index))) : "\(index + 1)",
                    text: option,
                    thumbnailURL: optionPreview,
                    accent: accent,
                    isOn: (choice.picked.map(Set.init) ?? selection).contains(index),
                    dimmed: settled && !(choice.picked ?? []).contains(index)
                ) { tap(index) }
                // Not `.disabled`: that greys the picks too, and they are the record.
                .allowsHitTesting(!settled)
            }

            if let custom = choice.customAnswer, !custom.isEmpty, choice.picked == nil {
                HStack(spacing: 8) {
                    Image(systemName: "text.quote")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                    Text(custom)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.text)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 6)
                .padding(.top, 4)
            }

            if choice.allowOther && !settled {
                if writingOther {
                    HStack(spacing: 8) {
                        TextField("Type your answer…", text: $otherText)
                            .textFieldStyle(.plain)
                            .font(Theme.body)
                            .foregroundStyle(Theme.text)
                            .focused($otherFocused)
                            .onSubmit(submitOther)
                            .onExitCommand { writingOther = false }
                        Button("Send", action: submitOther)
                            .buttonStyle(PrimaryButtonStyle())
                            .disabled(otherText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Theme.composer, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Theme.focusRing, lineWidth: 1)
                    )
                    .padding(.top, 6)
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)
                } else {
                    OptionRow(
                        letter: "…",
                        text: "Other…",
                        thumbnailURL: nil,
                        accent: accent,
                        isOn: false,
                        dimmed: false
                    ) {
                        writingOther = true
                        otherFocused = true
                    }
                }
            }

            if choice.multiple && !settled {
                HStack {
                    Spacer()
                    Button("Done") { model.answerChoice(message.id, of: agentID, picks: Array(selection)) }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(selection.isEmpty)
                }
                .padding([.top, .trailing], 6)
            }
        }
        // Rows have 12 pt corners 6 pt inside an 18 pt card: concentric.
        .padding(6)
        .frame(maxWidth: Theme.cardWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.askRadius, style: .continuous)
                .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
        )
        .onHover { hoveringFull = $0 }
        .animation(Theme.quick, value: hoveringFull)
    }

    private func tap(_ index: Int) {
        guard !settled else { return }
        if choice.multiple {
            if selection.contains(index) { selection.remove(index) } else { selection.insert(index) }
        } else {
            model.answerChoice(message.id, of: agentID, picks: [index])
        }
    }

    private func submitOther() {
        let trimmed = otherText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !settled else { return }
        model.answerChoiceCustom(message.id, of: agentID, text: trimmed)
        otherText = ""
        writingOther = false
    }
}

private struct ThumbnailStrip: View {
    let items: [(preview: MediaPreview, url: URL?)]
    let onOpen: (Int) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    ThumbnailTile(preview: item.preview, url: item.url) {
                        onOpen(index)
                    }
                }
            }
        }
    }
}

private struct ThumbnailTile: View {
    let preview: MediaPreview
    let url: URL?
    let action: () -> Void
    @State private var hovering = false

    private var caption: String {
        if let caption = preview.caption, !caption.isEmpty { return caption }
        return URL(fileURLWithPath: preview.path).deletingPathExtension().lastPathComponent
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                if let url {
                    PictureThumbnail(url: url, side: 82)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Theme.secondary.opacity(0.6).shown(when: hovering), lineWidth: 1.5)
                        )
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.raised)
                            .frame(width: 82, height: 82)
                        VStack(spacing: 4) {
                            Image(systemName: "photo")
                                .font(.system(size: 16))
                                .foregroundStyle(Theme.tertiary)
                            Text(caption)
                                .font(Theme.tag)
                                .foregroundStyle(Theme.tertiary)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 6)
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Theme.hairline, lineWidth: 1)
                    )
                }
                Text(caption)
                    .font(Theme.caption)
                    .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                    .lineLimit(1)
                    .frame(width: 82)
            }
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help("Preview \(caption)")
    }
}

/// Full-size preview of thumbnails on a choice card, with keyboard left/right navigation and Esc.
private struct ChoiceLightbox: View {
    let items: [(preview: MediaPreview, url: URL?)]
    @State private var index: Int
    let onClose: () -> Void
    @State private var image: NSImage?

    init(items: [(preview: MediaPreview, url: URL?)], initialIndex: Int, onClose: @escaping () -> Void) {
        self.items = items
        self._index = State(initialValue: min(max(initialIndex, 0), max(0, items.count - 1)))
        self.onClose = onClose
    }

    private var current: (preview: MediaPreview, url: URL?)? {
        items.indices.contains(index) ? items[index] : nil
    }

    private var caption: String {
        guard let current else { return "" }
        if let c = current.preview.caption, !c.isEmpty { return c }
        return URL(fileURLWithPath: current.preview.path).lastPathComponent
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(caption)
                    .font(Theme.title)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                if items.count > 1 {
                    Text("\(index + 1) of \(items.count)")
                        .font(Theme.meta)
                        .foregroundStyle(Theme.tertiary)
                }
                Spacer()
                Button("Close", action: onClose)
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Theme.raised)
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(8)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "photo")
                            .font(.system(size: 28))
                            .foregroundStyle(Theme.tertiary)
                        Text(current?.preview.path ?? "Image unavailable")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.secondary)
                    }
                }
            }
            .frame(minWidth: 520, maxWidth: 820, minHeight: 360, maxHeight: 560)

            if items.count > 1 {
                HStack(spacing: 10) {
                    Button { step(-1) } label: {
                        Label("Previous", systemImage: "chevron.left")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(index == 0)

                    Button { step(1) } label: {
                        Label("Next", systemImage: "chevron.right")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(index >= items.count - 1)
                }
            }
        }
        .padding(18)
        .background(Theme.canvas)
        .task(id: index) {
            guard let url = current?.url else { image = nil; return }
            image = await Task.detached { NSImage(contentsOf: url) }.value
        }
    }

    private func step(_ delta: Int) {
        let next = index + delta
        guard items.indices.contains(next) else { return }
        index = next
    }
}

private struct OptionRow: View {
    let letter: String
    let text: String
    let thumbnailURL: URL?
    let accent: Color
    let isOn: Bool
    let dimmed: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(letter)
                    .font(Theme.marker)
                    .foregroundStyle(isOn ? .white : hovering && !dimmed ? accent : Theme.secondary)
                    .frame(width: 22, height: 22)
                    .background(
                        isOn ? accent : hovering && !dimmed ? accent.opacity(0.14) : Theme.raised,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                if let thumbnailURL {
                    PictureThumbnail(url: thumbnailURL, side: 34)
                }
                Text(text)
                    .font(Theme.body)
                    .foregroundStyle(dimmed ? Theme.tertiary : Theme.text)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            // 22 pt badge with 6 pt corners, 6 pt inside a 12 pt row: concentric with it.
            .padding(6)
            .background(
                Theme.hover.shown(when: hovering && !dimmed),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.quiet)
        .onHover { hovering = $0 }
        .accessibilityLabel("\(letter). \(text)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
