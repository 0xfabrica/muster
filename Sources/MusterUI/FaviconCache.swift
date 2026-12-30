import AppKit
import MusterCore
import SwiftUI

/// Renders inline rounded-square site badges and GitHub PR status glyphs using exclusively local
/// bundled brand marks and SF Symbols — never making background network requests to untrusted
/// domains mentioned in chat messages. Website badges never subscribe to `AppModel`.
struct InlineLinkBadge: View {
    let kind: InlineLinkKind
    let size: CGFloat

    private var cornerRadius: CGFloat { max(3.5, (size * 0.28).rounded()) }

    var body: some View {
        switch kind {
        case let .pullRequest(owner, repo, number):
            PRLinkBadge(owner: owner, repo: repo, number: number, size: size)

        case let .website(_, brand):
            if let brand, let image = BrandImages.image(for: brand) {
                tile(image: image)
            } else {
                Image(systemName: "globe")
                    .font(.system(size: size * 0.72, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: size, height: size)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(Theme.hairlineStrong, lineWidth: 0.5)
                    }
            }
        }
    }

    private func tile(image: NSImage) -> some View {
        Image(nsImage: image)
            .resizable()
            .renderingMode(.original)
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .padding(size * 0.16)
            .frame(width: size, height: size)
            .background(Color.white, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Theme.hairlineStrong, lineWidth: 0.75)
            }
    }
}

/// Only PR link badges subscribe to `AppModel` for live open/waiting/merged status.
private struct PRLinkBadge: View {
    @Environment(AppModel.self) private var model
    let owner: String
    let repo: String
    let number: Int
    let size: CGFloat

    var body: some View {
        let status = model.pullRequestStatus(owner: owner, repo: repo, number: number)
        Image(systemName: status == .merged ? "arrow.triangle.merge" : status == .closed || status == .denied ? "xmark.circle" : "arrow.triangle.pull")
            .font(.system(size: size * 0.82, weight: .semibold))
            .foregroundStyle(prColor(status))
            .frame(width: size, height: size)
    }

    private func prColor(_ status: TrackedPR.Status) -> Color {
        switch status {
        case .merged: Theme.tint(.iris)
        case .closed, .denied: Theme.tertiary
        case .waiting: Theme.tint(.amber)
        case .open, .approved: Theme.tint(.sage)
        }
    }
}
