import CoreLocation
import MapKit
import RSTLiDARCore
import SwiftUI
import UIKit

@MainActor
final class RSTViewModel: ObservableObject {
    @Published var drafts: [TreeDraft] = []
    @Published var currentDraft: TreeDraft = TreeDraft()
    @Published var isEditingExistingDraft: Bool = false

    @Published var existingTrees: [ExistingTreeRecord] = []
    @Published var isLoadingTrees: Bool = false
    @Published var treeStatusMessage: String?

    @Published var localityCandidates: [LocalityCandidate] = []
    @Published var isLoadingLocalities: Bool = false

    @Published var isTreePointLocked: Bool = false
    @Published var snapMessage: String?
    @Published var duplicateWarning: String?
    @Published var validationBanner: String?
    @Published var saveSuccessToast: String?

    @Published var selectedTab: Int = 0
    @Published var isGuidedVoicePresented: Bool = false
    @Published var lastCompletedLiDARScan: CompletedLiDARScan?
    @Published var mapRegion = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 56.7182, longitude: 13.1292),
        span: MKCoordinateSpan(latitudeDelta: 0.015, longitudeDelta: 0.015)
    )

    // Settings (persisted in UserDefaults; WGS84 default!)
    @Published var coordinateSystem: TreeCoordinateSystem {
        didSet { UserDefaults.standard.set(coordinateSystem.rawValue, forKey: "rst.coordinateSystem") }
    }
    @Published var speechLocaleIdentifier: String {
        didSet { UserDefaults.standard.set(speechLocaleIdentifier, forKey: "rst.speechLocale") }
    }
    @Published var autoFetchSOSLocalities: Bool {
        didSet { UserDefaults.standard.set(autoFetchSOSLocalities, forKey: "rst.autoFetchSOS") }
    }
    @Published var enableMicroSnap: Bool {
        didSet { UserDefaults.standard.set(enableMicroSnap, forKey: "rst.microSnap") }
    }
    @Published var enforceSSTValidation: Bool {
        didSet { UserDefaults.standard.set(enforceSSTValidation, forKey: "rst.enforceSST") }
    }
    @Published var lidarMinFilterEnabled: Bool {
        didSet { UserDefaults.standard.set(lidarMinFilterEnabled, forKey: "rst.lidarMinFilterEnabled") }
    }
    @Published var lidarMinFilterDiameterCm: Double {
        didSet { UserDefaults.standard.set(lidarMinFilterDiameterCm, forKey: "rst.lidarMinFilterDiameterCm") }
    }
    /// Temporary diagnostic toggle: retain up to 10 recent LiDAR `.las` scans across app launches for field tuning.
    /// Turn OFF before App Store release to enforce strict session-only ephemeral cleanup.
    @Published var diagnosticKeepLiDAR: Bool {
        didSet { UserDefaults.standard.set(diagnosticKeepLiDAR, forKey: "rst.diagnosticKeepLiDAR") }
    }

    var lidarConfig: TrunkFittingEngine.Config {
        TrunkFittingEngine.Config(
            minFilterDiameterCm: lidarMinFilterEnabled ? lidarMinFilterDiameterCm : nil
        )
    }

    let taxa: [TreeTaxon]
    let formValues: TreeFormValues
    let locationManager = RSTLocationManager()
    let voiceHelper = TreeVoiceHelper()
    let guidedVoiceSession = GuidedTreeVoiceSession()
    let scanSessionCache = ScanSessionCache()

    var isPolish: Bool { speechLocaleIdentifier.hasPrefix("pl") }

    init() {
        self.taxa = TreeCatalogLoader.loadTaxa()
        self.formValues = TreeCatalogLoader.loadFormValues()

        let ud = UserDefaults.standard
        self.coordinateSystem = ud.string(forKey: "rst.coordinateSystem")
            .flatMap(TreeCoordinateSystem.init(rawValue:)) ?? .wgs84
        self.speechLocaleIdentifier = ud.string(forKey: "rst.speechLocale") ?? "sv-SE"
        self.autoFetchSOSLocalities = ud.object(forKey: "rst.autoFetchSOS") as? Bool ?? true
        self.enableMicroSnap = ud.object(forKey: "rst.microSnap") as? Bool ?? true
        self.enforceSSTValidation = ud.object(forKey: "rst.enforceSST") as? Bool ?? false
        self.lidarMinFilterEnabled = ud.object(forKey: "rst.lidarMinFilterEnabled") as? Bool ?? true
        let savedMinD = ud.object(forKey: "rst.lidarMinFilterDiameterCm") as? Double
        self.lidarMinFilterDiameterCm = savedMinD ?? TrunkFittingEngine.Config.defaultLowerFilterDiameterCm
        self.diagnosticKeepLiDAR = ud.object(forKey: "rst.diagnosticKeepLiDAR") as? Bool ?? true
    }

    func refreshDrafts() async {
        drafts = await TreeStore.shared.allDrafts()
    }

    // MARK: - Positioning & Micro-Snapping (≤ 5 m) & Duplicate Warning (≤ 20 m)

    func lockCurrentGPSAsTreePoint() async {
        let fix = await locationManager.snapshotFreshFix(timeoutSeconds: 4.0)
        guard let fix else {
            validationBanner = "Kunde inte hämta GPS-position. Kontrollera platsåtkomst."
            return
        }
        let acc = max(1, fix.horizontalAccuracy.rounded())
        await setLockedTreePoint(
            latitude: fix.coordinate.latitude,
            longitude: fix.coordinate.longitude,
            accuracyMeters: acc
        )
        mapRegion = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: currentDraft.latitude ?? fix.coordinate.latitude,
                                           longitude: currentDraft.longitude ?? fix.coordinate.longitude),
            span: MKCoordinateSpan(latitudeDelta: 0.004, longitudeDelta: 0.004)
        )
    }

    func setLockedTreePoint(latitude: Double, longitude: Double, accuracyMeters: Double? = nil) async {
        var finalLat = latitude
        var finalLon = longitude
        var snappedID: String?
        var snappedLocalName: String?
        snapMessage = nil

        // Micro-snap to existing SLU tree if within 5 meters (same rule as web app!)
        if enableMicroSnap, !existingTrees.isEmpty {
            var nearest: (tree: ExistingTreeRecord, dist: Double)?
            for tree in existingTrees {
                let d = SwedishGrid.distanceMeters(lat1: latitude, lon1: longitude, lat2: tree.latitude, lon2: tree.longitude)
                if d <= 5.0, nearest == nil || d < nearest!.dist {
                    nearest = (tree, d)
                }
            }
            if let hit = nearest {
                finalLat = hit.tree.latitude
                finalLon = hit.tree.longitude
                snappedID = hit.tree.id
                snapMessage = String(format: "Mikrosnappad %.1f m till befintligt träd: %@ (%@)", hit.dist, hit.tree.species, hit.tree.sourceProject)
                if !hit.tree.localName.isEmpty {
                    snappedLocalName = hit.tree.localName
                }
            }
        }

        currentDraft.latitude = finalLat
        currentDraft.longitude = finalLon
        currentDraft.snappedToExistingTreeID = snappedID
        if let acc = accuracyMeters {
            currentDraft.coordinateAccuracyMeters = acc
        } else if currentDraft.coordinateAccuracyMeters == nil {
            currentDraft.coordinateAccuracyMeters = 10
        }
        isTreePointLocked = true

        checkNearbyDuplicates(latitude: finalLat, longitude: finalLon)
        if let snappedLocalName {
            currentDraft.localName = snappedLocalName
            await refreshLocalityCandidates(latitude: finalLat, longitude: finalLon, autoSelectNearest: false)
        } else {
            // Always auto-select the nearest locality to the newly chosen map/GPS point!
            await refreshLocalityCandidates(latitude: finalLat, longitude: finalLon, autoSelectNearest: true)
        }
    }

    private func checkNearbyDuplicates(latitude: Double, longitude: Double) {
        var warnings: [String] = []
        for tree in existingTrees {
            let d = SwedishGrid.distanceMeters(lat1: latitude, lon1: longitude, lat2: tree.latitude, lon2: tree.longitude)
            if d <= 20.0 {
                warnings.append("\(tree.species) (\(Int(d.rounded())) m, \(tree.sourceProject))")
            }
        }
        for d in drafts where d.id != currentDraft.id {
            guard let lat = d.latitude, let lon = d.longitude else { continue }
            let dist = SwedishGrid.distanceMeters(lat1: latitude, lon1: longitude, lat2: lat, lon2: lon)
            if dist <= 20.0 {
                warnings.append("Utkast \(d.species) (\(Int(dist.rounded())) m)")
            }
        }
        duplicateWarning = warnings.isEmpty ? nil : "Möjlig dubblett inom 20 m: " + warnings.prefix(2).joined(separator: ", ")
    }

    // MARK: - SLU Tree Layers & Locality Lookup

    func loadExistingTreesForCurrentRegion() async {
        isLoadingTrees = true
        treeStatusMessage = nil
        defer { isLoadingTrees = false }

        do {
            let loaded = try await SLUTreeLayerService.shared.loadTrees(in: mapRegion)
            existingTrees = loaded
            let apCount = loaded.filter { $0.layerId == 0 }.count
            let tpCount = loaded.filter { $0.layerId == 1 }.count
            treeStatusMessage = "Laddade \(loaded.count) träd (\(apCount) Artportalen, \(tpCount) f.d. Trädportalen)."

            if let lat = currentDraft.latitude, let lon = currentDraft.longitude {
                checkNearbyDuplicates(latitude: lat, longitude: lon)
                await refreshLocalityCandidates(latitude: lat, longitude: lon)
            }
        } catch {
            treeStatusMessage = "Kunde inte hämta trädposter: \(error.localizedDescription)"
        }
    }

    func refreshLocalityCandidates(
        latitude: Double,
        longitude: Double,
        autoSelectNearest: Bool = true
    ) async {
        isLoadingLocalities = true
        defer { isLoadingLocalities = false }
        let cached = await TreeStore.shared.cachedLocalities()
        let candidates = await RSTLocalityService.shared.suggestLocalities(
            latitude: latitude,
            longitude: longitude,
            existingTrees: existingTrees,
            cachedLocalities: cached,
            querySOS: autoFetchSOSLocalities
        )
        localityCandidates = candidates
        // Default to the nearest locality calculated from the selected point (GPS or tapped map point),
        // without ever altering the tree's coordinates!
        if let best = candidates.first,
           (autoSelectNearest || currentDraft.localName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            currentDraft.localName = best.name
        }
    }

    // MARK: - LiDAR Trunk Measurement Commit (Issue #8)

    /// Commits a valid on-device LiDAR estimate directly into the editable `Stamomkrets` field
    /// without altering GPS coordinates, locality, or unrelated export fields.
    func applyLiDARScan(_ scan: CompletedLiDARScan) {
        if diagnosticKeepLiDAR {
            DiagnosticLiDARArchive.archiveScan(scan, tag: "commit")
        }
        guard scan.fit.isValid, let cm = scan.fit.roundedCircumferenceCm else { return }
        lastCompletedLiDARScan = scan
        currentDraft.stemCircumferenceCm = cm

        let hStr = scan.fit.actualMeasurementHeightMeters.map { String(format: "%.2f m", $0) } ?? "?"
        let uncStr = scan.fit.uncertaintyCm.map { "±\(Int($0.rounded())) cm" } ?? ""
        let note = "LiDAR: \(cm) cm \(uncStr) (\(scan.fit.heightMode.rawValue) @ \(hStr), \(scan.fit.quality.rawValue), \(Int(scan.fit.angularCoverageDegrees.rounded()))°)"
        if currentDraft.privateComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            currentDraft.privateComment = note
        } else if !currentDraft.privateComment.contains("LiDAR:") {
            currentDraft.privateComment += " | " + note
        }
    }

    // MARK: - Tree Photos Linked to Observation Point

    func attachPhoto(_ image: UIImage) throws {
        let filename = try TreePhotoStore.savePhoto(
            image,
            for: currentDraft.id,
            latitude: currentDraft.latitude,
            longitude: currentDraft.longitude
        )
        currentDraft.photoFilenames.append(filename)
    }

    func removePhoto(filename: String) {
        TreePhotoStore.deletePhoto(filename: filename, draftID: currentDraft.id)
        currentDraft.photoFilenames.removeAll { $0 == filename }
    }

    func allSavedDraftPhotoURLs() -> [URL] {
        drafts.flatMap { TreePhotoStore.existingPhotoURLs(for: $0) }
    }

    // MARK: - Voice Quick-Fill

    func toggleVoiceFill() {
        voiceHelper.toggleListening(localeIdentifier: speechLocaleIdentifier) { [weak self] transcript in
            guard let self else { return }
            TreeVoiceHelper.applyVoiceTranscript(transcript, to: &self.currentDraft, taxa: self.taxa)
        }
    }

    // MARK: - Save / Edit / Delete Drafts

    func saveCurrentDraft() async -> Bool {
        validationBanner = nil
        let missing = currentDraft.missingCoreFields
        if !missing.isEmpty {
            validationBanner = "Saknade obligatoriska fält: " + missing.joined(separator: ", ")
            return false
        }
        if enforceSSTValidation && !currentDraft.sstEvaluation.passes {
            validationBanner = currentDraft.sstEvaluation.message
            return false
        }

        do {
            try await TreeStore.shared.upsert(currentDraft)
            await refreshDrafts()
            saveSuccessToast = "Sparade \(currentDraft.species) (\(currentDraft.localName))"
            // Reset form & unlock tree point so the next tree automatically gets its own nearest locality
            currentDraft = TreeDraft()
            localityCandidates = []
            isEditingExistingDraft = false
            isTreePointLocked = false
            snapMessage = nil
            duplicateWarning = nil
            return true
        } catch {
            validationBanner = "Kunde inte spara: \(error.localizedDescription)"
            return false
        }
    }

    func startNewDraft() {
        if !isEditingExistingDraft && !currentDraft.photoFilenames.isEmpty {
            TreePhotoStore.deleteAllPhotos(for: currentDraft.id)
        }
        currentDraft = TreeDraft()
        isEditingExistingDraft = false
        isTreePointLocked = false
        snapMessage = nil
        duplicateWarning = nil
        validationBanner = nil
    }

    func editDraft(_ draft: TreeDraft) {
        currentDraft = draft
        isEditingExistingDraft = true
        isTreePointLocked = (draft.latitude != nil && draft.longitude != nil)
        validationBanner = nil
        selectedTab = 0
        if let lat = draft.latitude, let lon = draft.longitude {
            mapRegion = MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)
            )
            Task { await refreshLocalityCandidates(latitude: lat, longitude: lon, autoSelectNearest: false) }
        }
    }

    func deleteDraft(id: UUID) async {
        TreePhotoStore.deleteAllPhotos(for: id)
        try? await TreeStore.shared.delete(id: id)
        await refreshDrafts()
    }

    func clearAllDrafts() async {
        TreePhotoStore.deleteAllStoredPhotos()
        try? await TreeStore.shared.clearAll()
        await refreshDrafts()
    }

    // MARK: - Export Helpers

    func buildTSV(for items: [TreeDraft], includeHeaders: Bool = true) -> String {
        RSTExporter.exportTSV(items, coordinateSystem: coordinateSystem, includeHeaders: includeHeaders)
    }

    func buildXLSXFile(for items: [TreeDraft]) throws -> URL {
        let data = RSTExporter.exportXLSX(items, coordinateSystem: coordinateSystem, formValues: formValues)
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd_HHmmss"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("RST_Skyddsvarda_Trad_\(fmt.string(from: Date())).xlsx")
        try data.write(to: url, options: .atomic)
        return url
    }

    func buildGeoJSONFile(for items: [TreeDraft]) throws -> URL {
        let data = try RSTExporter.exportGeoJSON(items)
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd_HHmmss"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("RST_Skyddsvarda_Trad_\(fmt.string(from: Date())).geojson")
        try data.write(to: url, options: .atomic)
        return url
    }

    func buildBackupJSONFile() async throws -> URL {
        let data = try await TreeStore.shared.exportBackupJSON()
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd_HHmm"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("RST_Backup_\(fmt.string(from: Date())).json")
        try data.write(to: url, options: .atomic)
        return url
    }
}

@main
struct RSTApp: App {
    @StateObject private var model = RSTViewModel()

    var body: some Scene {
        WindowGroup {
            TabView(selection: $model.selectedTab) {
                FieldCaptureView(
                    model: model,
                    locationManager: model.locationManager,
                    voiceHelper: model.voiceHelper
                )
                .tabItem {
                    Label("Fält", systemImage: "tree.fill")
                }
                .tag(0)

                DraftsExportView(model: model)
                    .tabItem {
                        Label("Utkast", systemImage: "list.bullet.clipboard")
                    }
                    .badge(model.drafts.count)
                    .tag(1)

                RSTSettingsView(model: model)
                    .tabItem {
                        Label("Inställningar", systemImage: "gearshape")
                    }
                    .tag(2)
            }
            .tint(Color(red: 0.13, green: 0.42, blue: 0.27))
            .fullScreenCover(isPresented: $model.isGuidedVoicePresented) {
                GuidedTreeVoiceSheet(model: model, session: model.guidedVoiceSession)
            }
            .onReceive(NotificationCenter.default.publisher(for: .rstStartGuidedVoiceDialog)) { _ in
                _ = RSTGuidedLaunchHandoff.shared.consumePending()
                model.selectedTab = 0
                model.isGuidedVoicePresented = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
                Task { await model.scanSessionCache.clearAllTemporaryCaches() }
            }
            .task {
                // Sweep any orphaned temporary LiDAR scan caches left from an earlier crash/kill
                await model.scanSessionCache.sweepOrphanedCachesOnLaunch()
                RSTShortcuts.updateAppShortcutParameters()
                model.locationManager.requestPermission()
                await model.refreshDrafts()
                if let loc = model.locationManager.currentLocation {
                    model.mapRegion = MKCoordinateRegion(
                        center: loc.coordinate,
                        span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
                    )
                }
                if RSTGuidedLaunchHandoff.shared.consumePending() {
                    model.selectedTab = 0
                    model.isGuidedVoicePresented = true
                }
            }
        }
    }
}
