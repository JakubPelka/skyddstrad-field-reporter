import Foundation

/// Session-scoped temporary scan artifact manager.
///
/// Lifecycle guarantees (Issue #8 §4):
/// - Working scan caches live in a dedicated temporary folder, isolated from user-exported LAS files.
/// - Cancelled scans are discarded immediately.
/// - Completed last scan stays available in the current session for on-demand 2D/3D review & explicit LAS export.
/// - Orphaned temporary caches left after an unexpected iOS termination are swept automatically on the next launch.
/// - User-exported LAS files (copied to a separate user destination / share target) are NEVER deleted by cache cleanup.
public actor ScanSessionCache {
    private let cacheRootURL: URL
    private let activeSessionID: UUID

    public init(baseDirectory: URL? = nil, sessionID: UUID = UUID()) {
        let base = baseDirectory ?? FileManager.default.temporaryDirectory
        self.cacheRootURL = base.appendingPathComponent("RSTLiDARSessionCache", isDirectory: true)
        self.activeSessionID = sessionID
    }

    public var currentSessionDirectory: URL {
        cacheRootURL.appendingPathComponent(activeSessionID.uuidString, isDirectory: true)
    }

    /// Removes all temporary scan directories from previous app launches (crash/termination recovery).
    /// Leaves the active session directory and any user-exported files untouched.
    public func sweepOrphanedCachesOnLaunch() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: cacheRootURL, includingPropertiesForKeys: nil) else {
            return
        }
        for url in entries where url.lastPathComponent != activeSessionID.uuidString {
            try? fm.removeItem(at: url)
        }
    }

    /// Writes temporary session LAS working file (e.g. for share-sheet staging) inside the current session cache.
    public func writeWorkingLAS(points: [MeasuredPoint], filename: String) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: currentSessionDirectory, withIntermediateDirectories: true)
        let data = try LASWriter.encode(points: points)
        let url = currentSessionDirectory.appendingPathComponent(filename)
        try data.write(to: url, options: .atomic)
        return url
    }

    public func writeWorkingMetadata(
        fit: TrunkFitResult,
        pointCount: Int,
        telemetry: LASWriter.FieldTelemetry? = nil,
        filename: String
    ) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: currentSessionDirectory, withIntermediateDirectories: true)
        let data = try LASWriter.encodeMetadataJSON(fit: fit, pointCount: pointCount, telemetry: telemetry)
        let url = currentSessionDirectory.appendingPathComponent(filename)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Clears all temporary files for the current session (e.g. on Cancel or explicit cleanup).
    public func clearCurrentSession() {
        try? FileManager.default.removeItem(at: currentSessionDirectory)
    }

    /// Clears the entire temporary cache root (used on clean termination).
    public func clearAllTemporaryCaches() {
        try? FileManager.default.removeItem(at: cacheRootURL)
    }
}
