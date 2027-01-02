import Foundation
import RSTLiDARCore
import simd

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
            let metaData = try LASWriter.encodeMetadataJSON(
                fit: scan.fit,
                pointCount: scan.measuredPoints.count,
                telemetry: scan.telemetry,
                capturedAt: scan.capturedAt
            )
            try metaData.write(to: metaURL, options: .atomic)

            trimToMaxRetained(in: dir)
            return lasURL
        } catch {
            return nil
        }
    }

    public struct ArchivedScanSummary: Identifiable, Sendable {
        public var id: URL { lasURL }
        public let lasURL: URL
        public let metaURL: URL?
        public let fileName: String
        public let capturedAt: Date
        public let fileSizeBytes: Int
        public let tag: String
        public let metadata: LASWriter.MeasurementMetadata?

        public var formattedSize: String {
            ByteCountFormatter.string(fromByteCount: Int64(fileSizeBytes), countStyle: .file)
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

    public static func listEntries() -> [ArchivedScanSummary] {
        let dir = archiveDirectory
        let decoder = JSONDecoder()
        return listLASFiles().map { url in
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let base = url.deletingPathExtension().lastPathComponent
            let metaURL = dir.appendingPathComponent("\(base)_metadata.json")
            let metaData = try? Data(contentsOf: metaURL)
            let meta = metaData.flatMap { try? decoder.decode(LASWriter.MeasurementMetadata.self, from: $0) }
            let tag = base.hasSuffix("_cancel") ? "avbruten" : "sparad"
            return ArchivedScanSummary(
                lasURL: url,
                metaURL: FileManager.default.fileExists(atPath: metaURL.path) ? metaURL : nil,
                fileName: url.lastPathComponent,
                capturedAt: vals?.contentModificationDate ?? Date(),
                fileSizeBytes: vals?.fileSize ?? 0,
                tag: tag,
                metadata: meta
            )
        }
    }

    public static func deleteEntry(_ entry: ArchivedScanSummary) {
        try? FileManager.default.removeItem(at: entry.lasURL)
        if let meta = entry.metaURL {
            try? FileManager.default.removeItem(at: meta)
        }
    }

    /// Loads an archived LAS 1.2 (Format 0 or Format 2 RGB+ASPRS) off the main thread for the interactive 3D viewer.
    public static func loadScanForViewer(entry: ArchivedScanSummary) async throws -> CompletedLiDARScan {
        try await Task.detached(priority: .userInitiated) {
            let data = try Data(contentsOf: entry.lasURL)
            let parsed = try LASReader.decode(data)
            let hasRGB = parsed.colorsRGB16 != nil
            var points: [MeasuredPoint] = []
            points.reserveCapacity(parsed.points.count)

            var sum = SIMD3<Float>(0, 0, 0)
            for i in 0..<parsed.points.count {
                let p = parsed.points[i]
                let pos = SIMD3<Float>(Float(p.x), Float(p.y), Float(p.z))
                sum += pos
                let cls = i < parsed.classifications.count
                    ? (PointClassification(rawValue: parsed.classifications[i]) ?? .unclassified)
                    : .neverClassified
                let r: UInt8
                let g: UInt8
                let b: UInt8
                if let rgb = parsed.colorsRGB16?[i] {
                    r = UInt8(min(255, Int(rgb.x / 257)))
                    g = UInt8(min(255, Int(rgb.y / 257)))
                    b = UInt8(min(255, Int(rgb.z / 257)))
                } else {
                    r = 0; g = 0; b = 0
                }
                points.append(MeasuredPoint(
                    position: pos,
                    confidence: .high,
                    viewpointIndex: 0,
                    red: r,
                    green: g,
                    blue: b,
                    hasColor: hasRGB,
                    classification: cls
                ))
            }

            // Refit on load so the 3D cylinder & measurement ring overlay aligns cleanly with the archived cloud
            let mean = points.isEmpty ? SIMD3<Float>(0, 1.3, -2.5) : (sum / Float(points.count))
            let horiz = SIMD3<Float>(mean.x, 0, mean.z)
            let dir = simd_length(horiz) > 1e-4 ? simd_normalize(horiz) : SIMD3<Float>(0, 0, -1)
            let fit = TrunkFittingEngine.fit(
                points: points,
                targetRayOrigin: SIMD3<Float>(0, mean.y, 0),
                targetRayDirection: dir,
                cameraPositions: [],
                heightMode: .dbh130cm,
                config: TrunkFittingEngine.Config(minFilterDiameterCm: nil)
            )
            // If legacy LAS had no classification, classify it now so `Klass` & `Endast stam` work on old files too!
            let needsClass = !points.contains { $0.classification != .neverClassified }
            let finalPoints = needsClass ? TrunkFittingEngine.classifyPoints(points, using: fit) : points

            return CompletedLiDARScan(
                capturedAt: entry.capturedAt,
                measuredPoints: finalPoints,
                fit: fit,
                scanDurationSeconds: 0,
                timeToFirstEstimateSeconds: nil
            )
        }.value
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
