import Foundation
#if os(macOS)
import ImageIO
import UniformTypeIdentifiers
#endif

/// A picture made ready for a model: its longest side at most `maxSide`, as JPEG.
public enum PictureData {
    /// Every provider takes this size without cutting it down again.
    public static let maxSide = 1568

    /// `keepsTransparency` sends a cut-out as PNG, so an edit does not fill in what was clear.
    public static func prepare(_ url: URL, maxSide: Int = maxSide, keepsTransparency: Bool = false) -> TurnImage? {
#if os(macOS)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let clear = keepsTransparency && ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, (clear ? UTType.png : .jpeg).identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return TurnImage(mediaType: clear ? "image/png" : "image/jpeg", data: data as Data)
#else
        // Muster Server sends no pictures yet.
        nil
#endif
    }
}
