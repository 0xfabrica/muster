import Foundation
#if os(macOS)
import ImageIO
#endif

public enum PhotoError: LocalizedError {
    case notAnImage

    public var errorDescription: String? {
        switch self {
        case .notAnImage: "That file is not a picture Muster can read."
        }
    }
}

extension AppModel {
    /// The longest side a profile photo keeps; the sidebar shows it at 28 pt, the profile at 64.
    public static let photoSide = 512

    private var photoFile: URL {
        store.fileURL.deletingLastPathComponent().appendingPathComponent("profile.png")
    }

    /// The person's photo, if they chose one.
    public var userPhotoURL: URL? {
        _ = photoVersion
        return FileManager.default.fileExists(atPath: photoFile.path) ? photoFile : nil
    }

    /// Shrinks any picture macOS can read (HEIC, JPEG, PNG…) to a square-safe PNG beside the
    /// state file. The original stays where it was.
    public func setUserPhoto(from source: URL) throws {
#if os(macOS)
        guard let image = CGImageSourceCreateWithURL(source as CFURL, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(image, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: Self.photoSide,
              ] as CFDictionary)
        else { throw PhotoError.notAnImage }
        try FileManager.default.createDirectory(
            at: photoFile.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let temporary = photoFile.deletingLastPathComponent().appendingPathComponent("profile-new.png")
        guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, "public.png" as CFString, 1, nil)
        else { throw PhotoError.notAnImage }
        CGImageDestinationAddImage(destination, thumbnail, nil)
        guard CGImageDestinationFinalize(destination) else { throw PhotoError.notAnImage }
        _ = try? FileManager.default.removeItem(at: photoFile)
        try FileManager.default.moveItem(at: temporary, to: photoFile)
        photoVersion += 1
#else
        throw PhotoError.notAnImage
#endif
    }

    public func removeUserPhoto() {
        try? FileManager.default.removeItem(at: photoFile)
        photoVersion += 1
    }
}
