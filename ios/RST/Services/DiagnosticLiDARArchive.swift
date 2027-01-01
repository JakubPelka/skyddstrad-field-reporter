import Foundation
import RSTLiDARCore

/// Temporary diagnostic archive that keeps the last N LiDAR scans (uncompressed LAS 1.2 + JSON metadata)
/// across app restarts for field tuning. Controlled by a user toggle in Settings so it can be cleanly disabled
/// before App Store release (reverting strictly to ephemeral session-only cache).
public enum DiagnosticLiDARArchive {
    public static let maxRetainedScans: Int = 10

    public static var archiveDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport
            .appendingPathComponent("RST", isDirectory: true)
            .appendingPathComponent("DiagnosticLiDAR", isDirectory: true)
    }

    public static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "rst.diagnosticKeepLiDAR") as? Bool ?? true
    }

    /// Saves a measured LiDAR scan (LAS 1.2 + metadata JSON) into the rolling diagnostic archive
    /// and trims older entries beyond `maxRetainedScans`.
    @discardableResult
    public static func archiveScan(_ scan: CompletedLiDARScan, tag: String = "scan") -> URL? {
        guard isEnabled, scan.measuredPoints.count >= 500 else { return nil }
        let fm = FileManager.default
        let dir = archiveDirectory
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "yyyyMMdd_HHmmss"
            let stamp = fmt.string(from: scan.capturedAt)
            let baseName = "RST_Diag_\(stamp)_\(tag)"
            let lasURL = dir.appendingPathComponent("\(baseName).las")
            let metaURL = dir.appendingPathComponent("\(baseName)_metadata.json")

            let lasData = try LASWriter.encode(points: scan.measuredPoints, creationDate: scan.capturedAt)
            try lasData.write(to: lasURL, options: .atomic)
            let metaData = try LASWriter.encodeMetadataJSON(fit: scan.fit, pointCount: scan.measuredPoints.count)
            try metaData.write(to: metaURL, options: .atomic)

            trimToMaxRetained(in: dir)
            return lasURL
        } catch {
            return nil
        }
    }

    public static func listLASFiles() -> [URL] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: archiveDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return urls
            .filter { $0.pathExtension.lowercased() == "las" }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da > db
            }
    }

    public static func clearAll() {
        try? FileManager.default.removeItem(at: archiveDirectory)
    }

    private static func trimToMaxRetained(in dir: URL) {
        let lasFiles = listLASFiles()
        guard lasFiles.count > maxRetainedScans else { return }
        let fm = FileManager.default
        for old in lasFiles.dropFirst(maxRetainedScans) {
            try? fm.removeItem(at: old)
            let base = old.deletingPathExtension().lastPathComponent
            let meta = dir.appendingPathComponent("\(base)_metadata.json")
            try? fm.removeItem(at: meta)
        }
    }
}
