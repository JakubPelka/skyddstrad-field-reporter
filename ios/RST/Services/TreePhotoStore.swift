import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Local file-backed storage for tree photos linked to each `TreeDraft` observation point.
///
/// Photos are stored as JPEG (max 2048 px long edge) inside
/// `Application Support/SkyddsvardaTrad/Photos/<draftID>/` with optional EXIF GPS metadata
/// matching the locked tree coordinates so exported/shared photos remain geotagged to the tree.
public enum TreePhotoStore {
    private static var photosRootDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport
            .appendingPathComponent("SkyddsvardaTrad", isDirectory: true)
            .appendingPathComponent("Photos", isDirectory: true)
    }

    public static func directory(for draftID: UUID) -> URL {
        photosRootDirectory.appendingPathComponent(draftID.uuidString, isDirectory: true)
    }

    public static func fileURL(filename: String, draftID: UUID) -> URL {
        directory(for: draftID).appendingPathComponent(filename)
    }

    /// Saves a `UIImage` as a normalized, EXIF-geotagged JPEG linked to `draftID` and returns its filename.
    public static func savePhoto(
        _ image: UIImage,
        for draftID: UUID,
        latitude: Double?,
        longitude: Double?,
        capturedAt: Date = Date()
    ) throws -> String {
        let fm = FileManager.default
        let dir = directory(for: draftID)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let resized = resizeIfNeeded(image, maxDimension: 2048)
        let stamp = filenameTimestamp(from: capturedAt)
        let shortID = String(UUID().uuidString.prefix(6)).lowercased()
        let filename = "tree_\(stamp)_\(shortID).jpg"
        let targetURL = dir.appendingPathComponent(filename)

        let jpegData = encodeJPEGWithMetadata(
            image: resized,
            latitude: latitude,
            longitude: longitude,
            capturedAt: capturedAt,
            compressionQuality: 0.82
        ) ?? resized.jpegData(compressionQuality: 0.82)

        guard let data = jpegData else {
            throw NSError(domain: "TreePhotoStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Kunde inte komprimera bilden till JPEG."])
        }
        try data.write(to: targetURL, options: .atomic)
        return filename
    }

    public static func loadImage(filename: String, draftID: UUID) -> UIImage? {
        let url = fileURL(filename: filename, draftID: draftID)
        return UIImage(contentsOfFile: url.path)
    }

    public static func loadThumbnail(filename: String, draftID: UUID, maxPixelSize: Int = 360) -> UIImage? {
        let url = fileURL(filename: filename, draftID: draftID)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(contentsOfFile: url.path)
        }
        return UIImage(cgImage: cgImage)
    }

    public static func deletePhoto(filename: String, draftID: UUID) {
        let url = fileURL(filename: filename, draftID: draftID)
        try? FileManager.default.removeItem(at: url)
    }

    public static func deleteAllPhotos(for draftID: UUID) {
        try? FileManager.default.removeItem(at: directory(for: draftID))
    }

    public static func deleteAllStoredPhotos() {
        try? FileManager.default.removeItem(at: photosRootDirectory)
    }

    public static func existingPhotoURLs(for draft: TreeDraft) -> [URL] {
        let fm = FileManager.default
        return draft.photoFilenames
            .map { fileURL(filename: $0, draftID: draft.id) }
            .filter { fm.fileExists(atPath: $0.path) }
    }

    // MARK: - Internal Helpers

    private static func resizeIfNeeded(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > 0 else { return image }
        let scale = longest > maxDimension ? (maxDimension / longest) : 1.0
        let newSize = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }

    private static func encodeJPEGWithMetadata(
        image: UIImage,
        latitude: Double?,
        longitude: Double?,
        capturedAt: Date,
        compressionQuality: CGFloat
    ) -> Data? {
        guard let cgImage = image.cgImage else { return nil }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        var properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: compressionQuality
        ]

        if let lat = latitude, let lon = longitude, lat.isFinite, lon.isFinite {
            let utc = TimeZone(secondsFromGMT: 0)!
            let dateFmt = DateFormatter()
            dateFmt.locale = Locale(identifier: "en_US_POSIX")
            dateFmt.timeZone = utc
            dateFmt.dateFormat = "yyyy:MM:dd"

            let timeFmt = DateFormatter()
            timeFmt.locale = Locale(identifier: "en_US_POSIX")
            timeFmt.timeZone = utc
            timeFmt.dateFormat = "HH:mm:ss"

            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: abs(lat),
                kCGImagePropertyGPSLatitudeRef: lat >= 0 ? "N" : "S",
                kCGImagePropertyGPSLongitude: abs(lon),
                kCGImagePropertyGPSLongitudeRef: lon >= 0 ? "E" : "W",
                kCGImagePropertyGPSDateStamp: dateFmt.string(from: capturedAt),
                kCGImagePropertyGPSTimeStamp: timeFmt.string(from: capturedAt)
            ] as [CFString: Any]
        }

        CGImageDestinationAddImage(dest, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }

    private static func filenameTimestamp(from date: Date) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd_HHmmss"
        return fmt.string(from: date)
    }
}
