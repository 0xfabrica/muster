import AppKit
import MusterCore
import SwiftUI

/// A connector's face: the service's own mark, full color on a white tile like an app icon, or
/// the connector's SF Symbol on a quiet tile when there is no mark. Same size and corners either
/// way, so rows line up.
struct ConnectorIcon: View {
    let brand: String?
    let symbol: String
    var size: CGFloat = 40
    var dimmed = false

    /// 10 pt corners at 40 pt, scaled with the tile, so small icons keep the same shape.
    private var radius: CGFloat { (size / 4).rounded() }

    var body: some View {
        Group {
            if let image = brand.flatMap(BrandImages.image(for:)) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .padding(size * 0.2)
                    .frame(width: size, height: size)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
                    }
                    .saturation(dimmed ? 0 : 1)
                    .opacity(dimmed ? 0.55 : 1)
            } else {
                Image(systemName: symbol)
                    .font(Theme.Glyph.brand(size))
                    .foregroundStyle(dimmed ? Theme.tertiary : Theme.secondary)
                    .frame(width: size, height: size)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension ConnectorIcon {
    init(connector: Connector, size: CGFloat = 40) {
        self.init(
            brand: connector.templateID.flatMap(ConnectorCatalog.template(id:))?.brand,
            symbol: connector.symbol,
            size: size,
            dimmed: !connector.enabled
        )
    }

    init(template: ConnectorTemplate, size: CGFloat = 40) {
        self.init(brand: template.brand, symbol: template.symbol, size: size)
    }

    init(upcoming: UpcomingConnector, size: CGFloat = 40) {
        self.init(brand: upcoming.brand, symbol: upcoming.symbol, size: size)
    }
}

/// Parsed once per launch; `NSImage` keeps SVG as vectors, so one image serves every size.
@MainActor
enum BrandImages {
    private static var cache: [String: NSImage] = [:]
    private static var small: [String: NSImage] = [:]

    /// The mark fitted into a square for a menu row, centered whatever its own proportions. One-ink
    /// marks are templates, so the menu draws them in its own text color, light or dark.
    static func menuImage(for brand: String, side: CGFloat = 16) -> NSImage? {
        let key = "\(brand)@\(side)"
        if let cached = small[key] { return cached }
        guard let mark = image(for: brand), mark.size.width > 0, mark.size.height > 0 else { return nil }
        let scale = min(side / mark.size.width, side / mark.size.height)
        let size = CGSize(width: mark.size.width * scale, height: mark.size.height * scale)
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { _ in
            mark.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
            return true
        }
        image.isTemplate = BrandMarks.monochrome.contains(brand)
        small[key] = image
        return image
    }

    static func image(for brand: String) -> NSImage? {
        if let cached = cache[brand] { return cached }
        guard let svg = BrandMarks.svg[brand], let image = NSImage(data: Data(svg.utf8)) else { return nil }
        cache[brand] = image
        return image
    }
}
