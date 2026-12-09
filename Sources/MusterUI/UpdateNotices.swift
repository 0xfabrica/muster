import MusterCore
import SwiftUI

/// Newer versions of the person's own coding tools, checked once a launch. The check reads the
/// public package registry and sends nothing about the person.
@MainActor @Observable
public final class BrainUpdates {
    private(set) var items: [BrainUpdate]
    private(set) var updating: LocalBrain?
    /// The tool's last line when an update did not take.
    private(set) var notes: [LocalBrain: String] = [:]
    private let locator = LocalBrainLocator()
    private static let dismissedKey = "dismissedBrainUpdates"

    /// `seeded` shows these notices and skips the check, for snapshots.
    public init(seeded: [BrainUpdate]? = nil) {
        items = seeded ?? []
        checked = seeded != nil
    }

    private var checked: Bool

    func check() async {
        guard !checked else { return }
        checked = true
        var installed: [LocalBrain: String] = [:]
        var latest: [LocalBrain: String] = [:]
        for brain in LocalBrain.enabledCases {
            guard let have = await locator.version(of: brain) else { continue }
            installed[brain] = have
            latest[brain] = await LocalBrainLocator.latestVersion(of: brain, fetch: LocalBrainLocator.urlSession)
        }
        items = BrainUpdate.pending(installed: installed, latest: latest, dismissed: dismissed)
    }

    func dismiss(_ item: BrainUpdate) {
        var closed = dismissed
        closed[item.brain.rawValue] = item.latest
        UserDefaults.standard.set(closed, forKey: Self.dismissedKey)
        items.removeAll { $0.id == item.id }
    }

    func update(_ item: BrainUpdate) {
        updating = item.brain
        Task {
            let said = await locator.update(item.brain)
            let now = await locator.version(of: item.brain)
            updating = nil
            if let now, !LocalBrainLocator.isNewer(item.latest, than: now) {
                items.removeAll { $0.id == item.id }
            } else {
                notes[item.brain] = said
            }
        }
    }

    private var dismissed: [String: String] {
        UserDefaults.standard.dictionary(forKey: Self.dismissedKey) as? [String: String] ?? [:]
    }
}

/// The notices, stacked in the window's top corner; each slides in from the edge and away.
struct UpdateNotices: View {
    let updates: BrainUpdates
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(updates.items) { item in
                UpdateNotice(item: item, updating: updates.updating == item.brain, note: updates.notes[item.brain],
                             onUpdate: { updates.update(item) }, onDismiss: { updates.dismiss(item) })
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .opacity.combined(with: .scale(scale: 0.96))
                    ))
            }
        }
        .padding(.top, Theme.titleBand + 6)
        .padding(.trailing, 14)
        .animation(Theme.page, value: updates.items.map(\.id))
        .animation(Theme.settle, value: updates.updating)
    }
}

private struct UpdateNotice: View {
    let item: BrainUpdate
    let updating: Bool
    let note: String?
    let onUpdate: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let brand = item.brain.preset().brand, let mark = BrandImages.menuImage(for: brand, side: 18) {
                    Image(nsImage: mark).renderingMode(mark.isTemplate ? .template : .original)
                } else {
                    Image(systemName: "arrow.down.circle")
                }
            }
            .foregroundStyle(Theme.text)
            .frame(width: 30, height: 30)
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text("\(item.brain.name) update")
                    .font(Theme.rowTitle)
                    .foregroundStyle(Theme.text)
                Text(note ?? "\(item.installed) → \(item.latest)")
                    .font(Theme.rowDetail)
                    .foregroundStyle(note == nil ? Theme.secondary : Theme.tint(.amber))
                    .monospacedDigit()
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Same width whether it says Update or spins, so the card never shifts.
            ZStack {
                if updating { ProgressView().controlSize(.small) }
                Button("Update", action: onUpdate)
                    .buttonStyle(SecondaryButtonStyle())
                    .opacity(updating ? 0 : 1)
                    .disabled(updating)
            }
            .fixedSize()

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(Theme.Glyph.dismiss)
                    .foregroundStyle(Theme.tertiary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.quiet)
            .help("Not now. This version won't ask again.")
        }
        .padding(12)
        .frame(width: 340)
        .glassSurface(RoundedRectangle(cornerRadius: 16, style: .continuous), fallback: Theme.raised, ring: true)
        .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
        .accessibilityElement(children: .contain)
    }
}
