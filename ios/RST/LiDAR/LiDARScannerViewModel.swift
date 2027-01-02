import ARKit
import AVFoundation
import CoreLocation
import Foundation
import RSTLiDARCore
import SceneKit
import simd

/// Retained session-scoped snapshot of the last completed LiDAR scan for on-demand 2D/3D review
/// and explicit LAS export (cleared automatically when the app session ends).
public struct CompletedLiDARScan: Identifiable, Sendable {
    public let id: UUID
    public let capturedAt: Date
    public let measuredPoints: [MeasuredPoint]
    public let fit: TrunkFitResult
    public let scanDurationSeconds: Double
    public let timeToFirstEstimateSeconds: Double?
    public let telemetry: LASWriter.FieldTelemetry?

    public init(
        id: UUID = UUID(),
        capturedAt: Date = Date(),
        measuredPoints: [MeasuredPoint],
        fit: TrunkFitResult,
        scanDurationSeconds: Double,
        timeToFirstEstimateSeconds: Double?,
        telemetry: LASWriter.FieldTelemetry? = nil
    ) {
        self.id = id
        self.capturedAt = capturedAt
        self.measuredPoints = measuredPoints
        self.fit = fit
        self.scanDurationSeconds = scanDurationSeconds
        self.timeToFirstEstimateSeconds = timeToFirstEstimateSeconds
        self.telemetry = telemetry
    }
}

/// Manages live ARKit LiDAR depth capture, decoupled background fitting,
/// world-registered point-cloud coverage rendering, and mandatory live virtual cylinder + measurement ring.
@MainActor
final class LiDARScannerController: NSObject, ObservableObject, ARSessionDelegate {
    @Published private(set) var isLiDARSupported: Bool = ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
    @Published private(set) var cameraPermissionDenied: Bool = false
    @Published private(set) var trackingWarning: String?
    @Published private(set) var motionWarning: String?
    @Published private(set) var isMeshSLAMActive: Bool = false
    @Published private(set) var latestRGBObservation: RGBTrunkObservation?
    @Published private(set) var currentFit: TrunkFitResult
    @Published private(set) var hasLockedBestFit: Bool = false
    @Published private(set) var bestFitUpgradeCount: Int = 0
    @Published private(set) var pointCount: Int = 0
    @Published private(set) var viewpointCount: Int = 0
    @Published private(set) var walkedDistanceMeters: Double = 0
    @Published private(set) var elapsedSeconds: Double = 0
    @Published private(set) var timeToFirstEstimateSeconds: Double?
    @Published var heightMode: MeasurementHeightMode = .dbh130cm {
        didSet {
            heightModeSnapshot = heightMode
            clearBestFitLock()
            triggerRefitNow()
        }
    }
    @Published var minFilterDiameterCm: Double? = TrunkFittingEngine.Config.defaultLowerFilterDiameterCm {
        didSet {
            minFilterDiameterCmSnapshot = minFilterDiameterCm
            clearBestFitLock()
            triggerRefitNow()
        }
    }

    // SceneKit overlay nodes attached to the live ARSCNView scene
    weak var arView: ARSCNView?
    private let overlayRootNode = SCNNode()
    private var pointCloudNode = SCNNode()
    private var cylinderNode = SCNNode()
    private var ringNode = SCNNode()
    private var labelNode = SCNNode()

    // Background processing state (decoupled from 60fps AR render thread!)
    private let processingQueue = DispatchQueue(label: "se.perun.rst.lidar.processing", qos: .userInitiated)
    private var accumulator = VoxelPointAccumulator(voxelSizeMeters: 0.015, maxPoints: 250_000)
    private var lastSampleTime: TimeInterval = 0
    private nonisolated(unsafe) var lastQueuedSampleTime: TimeInterval = 0
    private var lastFitTime: TimeInterval = 0
    private var lastPoseTimestamp: TimeInterval = 0
    private var lastCameraTransform: simd_float4x4?
    private var lastFastMotionTimestamp: TimeInterval = 0
    private var trackingNormalSince: TimeInterval?
    private var lockedTargetAnchor: SIMD3<Float>?
    private var latestGroundY: Float?
    private var latestTrunkRadiusMeters: Float?
    private var trunkARAnchorID: UUID?
    private var lastTrunkAnchorTransform: simd_float4x4?
    private var recentRGBObservations: [RGBTrunkObservation] = []
    private var rgbAnchorCameraPos: SIMD3<Float>?
    private var latestFusedRGB: RGBTrunkObservation?
    private var isFittingInFlight = false
    private var scanStartedAt: Date = Date()
    private var latestRayOrigin = SIMD3<Float>(0, 1.3, 0)
    private var latestRayDirection = SIMD3<Float>(0, 0, -1)
    private var elapsedTimer: Timer?

    // Visual stabilization & Best-Fit lock state (eliminates flickering values so the user
    // never has to hunt for the "best" moment — background scanning silently upgrades only on better fits!)
    private var lockedBestFit: TrunkFitResult?
    private var lastRenderedLabelSignature: String?
    private var consecutiveInvalidAfterLock: Int = 0
    private var smoothedBase: SIMD3<Float>?
    private var smoothedAxis: SIMD3<Float>?
    private var smoothedRadius: Double?
    private var smoothedMeasHeight: Double?

    override init() {
        self.currentFit = .empty(guidance: .aimAtTrunkAndGround, heightMode: .dbh130cm, totalPoints: 0, viewpoints: 0)
        super.init()
    }

    func attach(arView: ARSCNView) {
        self.arView = arView
        arView.session.delegate = self
        if overlayRootNode.parent == nil {
            arView.scene.rootNode.addChildNode(overlayRootNode)
            overlayRootNode.addChildNode(pointCloudNode)
            overlayRootNode.addChildNode(cylinderNode)
            overlayRootNode.addChildNode(ringNode)
            let billboard = SCNBillboardConstraint()
            billboard.freeAxes = [.X, .Y]
            labelNode.constraints = [billboard]
            labelNode.renderingOrder = 100
            labelNode.isHidden = true
            overlayRootNode.addChildNode(labelNode)
        }
        startScanning()
    }

    func startScanning() {
        guard isLiDARSupported else { return }

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted:
            cameraPermissionDenied = true
            return
        case .notDetermined:
            Task { @MainActor [weak self] in
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                guard let self else { return }
                self.cameraPermissionDenied = !granted
                if granted { self.runARSession() }
            }
        case .authorized:
            cameraPermissionDenied = false
            runARSession()
        @unknown default:
            runARSession()
        }
    }

    private func runARSession() {
        guard let arView else { return }
        resetAccumulator()

        let config = ARWorldTrackingConfiguration()
        // Fuse IMU/INS gravity alignment + visual photogrammetry SLAM + LiDAR depth/mesh loop closure
        config.worldAlignment = .gravity
        config.isAutoFocusEnabled = true
        // Request RAW unsmoothed `.sceneDepth` first!
        // Apple's `.smoothedSceneDepth` blurs sharp bark-to-sky depth discontinuities into 40–95 cm comet tails.
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        } else if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
            config.frameSemantics.insert(.smoothedSceneDepth)
        }
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
            isMeshSLAMActive = true
        } else {
            isMeshSLAMActive = false
        }
        config.planeDetection = [.horizontal]
        config.environmentTexturing = .none
        arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])

        scanStartedAt = Date()
        timeToFirstEstimateSeconds = nil
        elapsedSeconds = 0
        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.elapsedSeconds = Date().timeIntervalSince(self.scanStartedAt)
            }
        }
    }

    func resetScan() {
        resetAccumulator()
        scanStartedAt = Date()
        timeToFirstEstimateSeconds = nil
        elapsedSeconds = 0
        currentFit = .empty(guidance: .aimAtTrunkAndGround, heightMode: heightMode, totalPoints: 0, viewpoints: 0)
        pointCount = 0
        viewpointCount = 0
        walkedDistanceMeters = 0
        latestRGBObservation = nil
        motionWarning = nil
        clearBestFitLock()
        pointCloudNode.geometry = nil
    }

    private func clearBestFitLock() {
        lockedBestFit = nil
        hasLockedBestFit = false
        bestFitUpgradeCount = 0
        lastRenderedLabelSignature = nil
        consecutiveInvalidAfterLock = 0
        smoothedBase = nil
        smoothedAxis = nil
        smoothedRadius = nil
        smoothedMeasHeight = nil
        cylinderNode.isHidden = true
        ringNode.isHidden = true
        labelNode.isHidden = true
    }

    func stopAndReleaseResources() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        arView?.session.pause()
        arView?.session.delegate = nil
        overlayRootNode.removeFromParentNode()
        pointCloudNode.geometry = nil
        cylinderNode.geometry = nil
        ringNode.geometry = nil
        labelNode.geometry = nil
    }

    private func resetAccumulator() {
        processingQueue.async { [weak self] in
            self?.accumulator.reset()
            self?.lastSampleTime = 0
            self?.lastQueuedSampleTime = 0
            self?.lastFitTime = 0
            self?.lastPoseTimestamp = 0
            self?.lastCameraTransform = nil
            self?.lastFastMotionTimestamp = 0
            self?.trackingNormalSince = nil
            self?.lockedTargetAnchor = nil
            self?.latestGroundY = nil
            self?.latestTrunkRadiusMeters = nil
            self?.trunkARAnchorID = nil
            self?.lastTrunkAnchorTransform = nil
            self?.recentRGBObservations.removeAll()
            self?.rgbAnchorCameraPos = nil
            self?.latestFusedRGB = nil
            self?.isFittingInFlight = false
        }
    }

    /// Snapshot current scan for Finish acceptance or on-demand 2D/3D review,
    /// classifying every measured point into ASPRS Tree / Ground / LowVeg / Unclassified
    /// and capturing GPS, compass azimuth, distance, and RGB optical silhouette telemetry.
    func snapshotCompletedScan(
        location: CLLocation? = nil,
        headingDegrees: Double? = nil
    ) async -> CompletedLiDARScan {
        let fitSnapshot = currentFit
        let (points, fusedRGB, camPos): ([MeasuredPoint], RGBTrunkObservation?, SIMD3<Float>) = await withCheckedContinuation { cont in
            processingQueue.async { [weak self] in
                let raw = self?.accumulator.allMeasuredPoints() ?? []
                let classified = TrunkFittingEngine.classifyPoints(raw, using: fitSnapshot)
                cont.resume(returning: (classified, self?.latestFusedRGB, self?.latestRayOrigin ?? .zero))
            }
        }
        let activeRGB = fitSnapshot.rgbObservation ?? fusedRGB
        let camDist: Double? = {
            if let base = fitSnapshot.stemBaseWorld, let axis = fitSnapshot.stemAxisWorld {
                let target = base + axis * Float(fitSnapshot.actualMeasurementHeightMeters ?? 1.3)
                return Double(hypot(target.x - camPos.x, target.z - camPos.z))
            }
            return activeRGB?.frontDepthMeters
        }()
        let validLoc = (location != nil && (location?.horizontalAccuracy ?? -1) >= 0) ? location : nil
        let telemetry = LASWriter.FieldTelemetry(
            latitude: validLoc?.coordinate.latitude,
            longitude: validLoc?.coordinate.longitude,
            gpsAccuracyMeters: validLoc.map { max(1.0, $0.horizontalAccuracy.rounded()) },
            cameraAzimuthDegrees: headingDegrees.map { ($0.truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0) },
            cameraDistanceToTrunkMeters: camDist,
            rgbSilhouetteDiameterCm: activeRGB?.estimatedDiameterCm,
            rgbSilhouetteConfidence: activeRGB?.confidence,
            rgbEdgeSpanDegrees: activeRGB?.edgeSpanDegrees
        )
        return CompletedLiDARScan(
            capturedAt: Date(),
            measuredPoints: points,
            fit: fitSnapshot,
            scanDurationSeconds: elapsedSeconds,
            timeToFirstEstimateSeconds: timeToFirstEstimateSeconds,
            telemetry: telemetry
        )
    }

    private func triggerRefitNow() {
        let mode = heightMode
        let minFilter = minFilterDiameterCm
        processingQueue.async { [weak self] in
            guard let self, !self.isFittingInFlight else { return }
            let pts = self.accumulator.allMeasuredPoints()
            guard pts.count >= 60 else { return }
            self.isFittingInFlight = true
            let rayO = self.latestRayOrigin
            let rayD = self.latestRayDirection
            let camPositions = self.accumulator.allViewpointPositions()
            let lockedAnchor = self.lockedTargetAnchor
            let fit = TrunkFittingEngine.fit(
                points: pts,
                targetRayOrigin: rayO,
                targetRayDirection: rayD,
                targetFocusPoint: lockedAnchor,
                cameraPositions: camPositions,
                rgbObservation: self.latestFusedRGB,
                heightMode: mode,
                config: TrunkFittingEngine.Config(minFilterDiameterCm: minFilter)
            )
            self.isFittingInFlight = false
            Task { @MainActor [weak self] in
                self?.applyFitUpdate(fit)
            }
        }
    }

    // MARK: - ARSessionDelegate

    nonisolated func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool {
        // Keep unified world coordinate map if user briefly lowers phone or walks around a large tree
        true
    }

    nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        // If ARKit's visual-inertial SLAM adjusts our physical trunk ARAnchor during a lateral step / loop closure,
        // apply that exact rigid delta to the accumulated cloud so rendered points stay glued to the real bark!
        for anchor in anchors {
            let anchorID = anchor.identifier
            let newTransform = anchor.transform
            processingQueue.async { [weak self] in
                guard let self, self.trunkARAnchorID == anchorID else { return }
                guard let prevTransform = self.lastTrunkAnchorTransform else {
                    self.lastTrunkAnchorTransform = newTransform
                    return
                }
                let prevPos = SIMD3<Float>(prevTransform.columns.3.x, prevTransform.columns.3.y, prevTransform.columns.3.z)
                let newPos = SIMD3<Float>(newTransform.columns.3.x, newTransform.columns.3.y, newTransform.columns.3.z)
                let shiftMeters = simd_distance(prevPos, newPos)
                guard shiftMeters >= 0.015 && shiftMeters <= 0.45 else { return }

                let delta = simd_mul(newTransform, prevTransform.inverse)
                self.lastTrunkAnchorTransform = newTransform
                self.accumulator.applyWorldTransform(delta)
                if let prevAnchor = self.lockedTargetAnchor {
                    let p4 = delta * SIMD4<Float>(prevAnchor.x, prevAnchor.y, prevAnchor.z, 1.0)
                    self.lockedTargetAnchor = SIMD3<Float>(p4.x, p4.y, p4.z)
                }
                if let gy = self.latestGroundY {
                    self.latestGroundY = gy + (newPos.y - prevPos.y)
                }
                let displayPts = self.accumulator.displayPoints(maxCount: 12_000)
                Task { @MainActor [weak self] in
                    self?.updatePointCloudOverlay(points: displayPts)
                }
            }
        }
    }

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let timestamp = frame.timestamp
        let trackingState = frame.camera.trackingState

        // Handle tracking quality warning cleanly
        let warning: String?
        switch trackingState {
        case .normal:
            warning = nil
        case .notAvailable:
            warning = "AR-spårning ej redo – vänta ett ögonblick."
        case .limited(let reason):
            switch reason {
            case .excessiveMotion: warning = "Rör dig långsammare – för snabb rörelse."
            case .insufficientFeatures: warning = "Rikta mot stammen och marken (låg struktur)."
            case .initializing: warning = "Initierar IMU + LiDAR-spårning…"
            case .relocalizing: warning = "Återställer kameraposition i skanningen…"
            @unknown default: warning = "Begränsad spårning."
            }
        }

        // Prefer RAW unsmoothed `sceneDepth` over `smoothedSceneDepth`!
        // Apple's `smoothedSceneDepth` blurs depth across sharp foreground-to-sky trunk silhouettes,
        // painting 40–95 cm "comet tails" behind left & right bark edges even at high confidence.
        guard case .normal = trackingState,
              let sceneDepth = frame.sceneDepth ?? frame.smoothedSceneDepth else {
            processingQueue.async { [weak self] in
                self?.trackingNormalSince = nil
                self?.lastCameraTransform = nil
            }
            Task { @MainActor [weak self] in
                self?.trackingWarning = warning
                self?.motionWarning = nil
            }
            return
        }

        // Throttle pixel-buffer retention BEFORE entering async queue so ARKit's camera buffer pool never stalls!
        let shouldSampleFrame = (timestamp - lastQueuedSampleTime) >= 0.16
        if shouldSampleFrame {
            lastQueuedSampleTime = timestamp
        }
        let depthMap: CVPixelBuffer? = shouldSampleFrame ? sceneDepth.depthMap : nil
        let confidenceMap: CVPixelBuffer? = shouldSampleFrame ? sceneDepth.confidenceMap : nil
        let capturedImage: CVPixelBuffer? = shouldSampleFrame ? frame.capturedImage : nil
        let intrinsics = frame.camera.intrinsics
        let imageRes = frame.camera.imageResolution
        let worldFromCamera = frame.camera.transform

        processingQueue.async { [weak self] in
            guard let self else { return }

            // Post-relocalization settle cooldown (0.35s) so VIO/IMU pose converges before merging points
            if self.trackingNormalSince == nil {
                self.trackingNormalSince = timestamp
            }
            let settled = (timestamp - (self.trackingNormalSince ?? timestamp)) >= 0.35

            // IMU-fused camera motion gate: Apple's raw sceneDepth lags camera.transform by ~50–70 ms during
            // active side-steps or wrist pans. Pausing point fusion above ~24°/s or 0.50 m/s (+ 120 ms settle)
            // eliminates mid-step lateral smearing so every viewpoint locks cleanly onto the bark!
            var shouldPauseFusionForMotion = false
            var showFastMotionWarning = false
            if let prevTransform = self.lastCameraTransform, self.lastPoseTimestamp > 0 {
                let dt = timestamp - self.lastPoseTimestamp
                if dt > 0.005 && dt < 0.5 {
                    let prevPos = SIMD3<Float>(prevTransform.columns.3.x, prevTransform.columns.3.y, prevTransform.columns.3.z)
                    let curPos = SIMD3<Float>(worldFromCamera.columns.3.x, worldFromCamera.columns.3.y, worldFromCamera.columns.3.z)
                    let linearSpeed = Double(simd_distance(prevPos, curPos)) / dt

                    let qPrev = simd_quatf(prevTransform)
                    let qCur = simd_quatf(worldFromCamera)
                    let qDelta = simd_mul(qCur, qPrev.inverse)
                    let dotClamped = min(1.0, max(-1.0, Double(abs(qDelta.real))))
                    let angleRad = 2.0 * acos(dotClamped)
                    let angularSpeed = angleRad / dt

                    if angularSpeed > 0.42 || linearSpeed > 0.50 {
                        shouldPauseFusionForMotion = true
                        self.lastFastMotionTimestamp = timestamp
                    }
                    if angularSpeed > 0.95 || linearSpeed > 1.15 {
                        showFastMotionWarning = true
                    }
                }
            }
            if (timestamp - self.lastFastMotionTimestamp) < 0.12 {
                shouldPauseFusionForMotion = true
            }
            self.lastCameraTransform = worldFromCamera
            self.lastPoseTimestamp = timestamp

            // Only process depth + RGB on throttled 6 Hz ticks
            guard shouldSampleFrame, let depthMap else { return }
            self.lastSampleTime = timestamp

            guard settled else {
                Task { @MainActor [weak self] in
                    self?.trackingWarning = "Stabiliserar kameraposition…"
                    self?.motionWarning = nil
                }
                return
            }

            let camPos = SIMD3<Float>(worldFromCamera.columns.3.x, worldFromCamera.columns.3.y, worldFromCamera.columns.3.z)
            let camForward = simd_normalize(SIMD3<Float>(-worldFromCamera.columns.2.x, -worldFromCamera.columns.2.y, -worldFromCamera.columns.2.z))
            self.latestRayOrigin = camPos
            self.latestRayDirection = camForward

            // Always register camera travel path in world space so walk-around progress updates smoothly
            let vpIndex = self.accumulator.registerViewpoint(cameraPosition: camPos)

            if !shouldPauseFusionForMotion {
                let extracted = Self.unprojectDepthFrame(
                    depthMap: depthMap,
                    confidenceMap: confidenceMap,
                    capturedImage: capturedImage,
                    intrinsics: intrinsics,
                    imageResolution: imageRes,
                    worldFromCamera: worldFromCamera,
                    viewpointIndex: vpIndex
                )
                // MLS-style 2D XZ Huber-ICP scan-to-map registration against existing bark points
                // eliminates residual VIO translational drift when taking a step sideways!
                self.accumulator.alignAndAppend(
                    extracted,
                    trunkCenterHint: self.lockedTargetAnchor,
                    groundYHint: self.latestGroundY,
                    trunkRadiusHint: self.latestTrunkRadiusMeters
                )

                // Real-time RGB-width + LiDAR-center-depth silhouette observation across 7 gravity-aligned bands (1.05–1.55 m)
                if let capturedImage,
                   let rgbObs = Self.extractRGBTrunkObservation(
                       depthMap: depthMap,
                       confidenceMap: confidenceMap,
                       capturedImage: capturedImage,
                       intrinsics: intrinsics,
                       imageResolution: imageRes,
                       worldFromCamera: worldFromCamera,
                       groundY: self.latestGroundY,
                       lockedAnchor: self.lockedTargetAnchor
                   ) {
                    if let prevCam = self.rgbAnchorCameraPos, simd_distance(prevCam, camPos) > 0.65 {
                        self.recentRGBObservations.removeAll()
                    }
                    self.rgbAnchorCameraPos = camPos
                    self.recentRGBObservations.append(rgbObs)
                    if self.recentRGBObservations.count > 10 {
                        self.recentRGBObservations.removeFirst(self.recentRGBObservations.count - 10)
                    }
                    self.latestFusedRGB = RGBTrunkSilhouetteEstimator.fuseTemporalObservations(self.recentRGBObservations)
                }
            }

            let displayPts = self.accumulator.displayPoints(maxCount: 12_000)
            let totalCount = self.accumulator.pointCount
            let vpCount = self.accumulator.independentViewpointCount
            let walkedMeters = self.accumulator.walkedDistanceMeters
            let fusedRGBSnapshot = self.latestFusedRGB

            // Refit asynchronously ~every 0.45s
            var newFit: TrunkFitResult?
            var anchorToPlace: SIMD3<Float>?
            if !self.isFittingInFlight, totalCount >= 80, (timestamp - self.lastFitTime) >= 0.45 {
                self.isFittingInFlight = true
                self.lastFitTime = timestamp
                let allPts = self.accumulator.allMeasuredPoints()
                let camPositions = self.accumulator.allViewpointPositions()
                let mode = self.heightModeSnapshot
                let minFilter = self.minFilterDiameterCmSnapshot
                let lockedAnchor = self.lockedTargetAnchor
                let candidateFit = TrunkFittingEngine.fit(
                    points: allPts,
                    targetRayOrigin: camPos,
                    targetRayDirection: camForward,
                    targetFocusPoint: lockedAnchor,
                    cameraPositions: camPositions,
                    rgbObservation: fusedRGBSnapshot,
                    heightMode: mode,
                    config: TrunkFittingEngine.Config(minFilterDiameterCm: minFilter)
                )
                if let gp = candidateFit.groundPointWorld {
                    self.latestGroundY = gp.y
                }
                // Once we have a valid trunk fit, lock/refine the world-space stem anchor AND plant a physical
                // ARAnchor on the trunk so ARKit SLAM loop-closure keeps our point cloud glued to the bark!
                if candidateFit.isValid, let base = candidateFit.stemBaseWorld, let axis = candidateFit.stemAxisWorld {
                    let stemMid = base + axis * 1.1
                    if let prev = self.lockedTargetAnchor {
                        self.lockedTargetAnchor = simd_mix(prev, stemMid, SIMD3<Float>(repeating: 0.35))
                    } else {
                        self.lockedTargetAnchor = stemMid
                    }
                    if let diamCm = candidateFit.diameterCm {
                        self.latestTrunkRadiusMeters = Float(diamCm / 200.0)
                    }
                    if self.trunkARAnchorID == nil {
                        anchorToPlace = stemMid
                    }
                }
                newFit = candidateFit
                self.isFittingInFlight = false
            }

            let fastHint: String? = showFastMotionWarning ? "Rör dig något lugnare för skarp sammanslagning." : nil

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.trackingWarning = nil
                self.motionWarning = fastHint
                self.pointCount = totalCount
                self.viewpointCount = vpCount
                self.walkedDistanceMeters = walkedMeters
                self.latestRGBObservation = fusedRGBSnapshot
                self.updatePointCloudOverlay(points: displayPts)
                if let anchorPos = anchorToPlace, let session = self.arView?.session {
                    var t = matrix_identity_float4x4
                    t.columns.3 = SIMD4<Float>(anchorPos.x, anchorPos.y, anchorPos.z, 1.0)
                    let arAnchor = ARAnchor(name: "rst.trunk", transform: t)
                    session.add(anchor: arAnchor)
                    let newID = arAnchor.identifier
                    self.processingQueue.async { [weak self] in
                        guard let self, self.trunkARAnchorID == nil else { return }
                        self.trunkARAnchorID = newID
                        self.lastTrunkAnchorTransform = t
                    }
                }
                if let fit = newFit {
                    self.applyFitUpdate(fit)
                }
            }
        }
    }

    // Thread-safe shadows of settings for background fitting queue
    private nonisolated(unsafe) var heightModeSnapshot: MeasurementHeightMode = .dbh130cm
    private nonisolated(unsafe) var minFilterDiameterCmSnapshot: Double? = TrunkFittingEngine.Config.defaultLowerFilterDiameterCm

    private func applyFitUpdate(_ fit: TrunkFitResult) {
        heightModeSnapshot = heightMode
        minFilterDiameterCmSnapshot = minFilterDiameterCm

        // If user enabled a minimum diameter filter and the detected trunk is below it, show immediately
        if case .belowMinimumDiameterFilter = fit.guidance, lockedBestFit == nil {
            currentFit = fit
            updateLiveCylinderAndRing(fit: fit)
            return
        }

        // Best-Fit Ratchet:
        // Once a valid trunk candidate is found, lock and display it steadily (ring + floating AR tree label
        // + bottom card). Background scanning continues silently and ONLY upgrades the displayed result when
        // a meaningfully better candidate is achieved — never downgrading or flickering!
        if let existingBest = lockedBestFit {
            if TrunkFittingEngine.shouldPromoteCandidate(fit, over: existingBest) {
                lockedBestFit = fit
                hasLockedBestFit = true
                bestFitUpgradeCount += 1
                currentFit = fit
                updateLiveCylinderAndRing(fit: fit)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } else {
                // Keep showing the rock-solid best fit; only gently refresh label placement relative to camera
                updateLabelPositionOnly(for: existingBest)
            }
            return
        }

        if fit.isValid {
            lockedBestFit = fit
            hasLockedBestFit = true
            bestFitUpgradeCount = 1
            consecutiveInvalidAfterLock = 0
            currentFit = fit
            if timeToFirstEstimateSeconds == nil {
                timeToFirstEstimateSeconds = Date().timeIntervalSince(scanStartedAt)
            }
            updateLiveCylinderAndRing(fit: fit)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } else {
            smoothedBase = nil
            smoothedAxis = nil
            smoothedRadius = nil
            smoothedMeasHeight = nil
            currentFit = fit
            updateLiveCylinderAndRing(fit: fit)
        }
    }

    // MARK: - Hybrid LiDAR + Camera RGB Unprojection (Stem-Zone Densification & Optical Edge Snapping)

    private nonisolated static func unprojectDepthFrame(
        depthMap: CVPixelBuffer,
        confidenceMap: CVPixelBuffer?,
        capturedImage: CVPixelBuffer?,
        intrinsics: simd_float3x3,
        imageResolution: CGSize,
        worldFromCamera: simd_float4x4,
        viewpointIndex: UInt16
    ) -> [MeasuredPoint] {
        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }

        if let conf = confidenceMap {
            CVPixelBufferLockBaseAddress(conf, .readOnly)
        }
        defer {
            if let conf = confidenceMap {
                CVPixelBufferUnlockBaseAddress(conf, .readOnly)
            }
        }

        let hasYCbCr = capturedImage.map { CVPixelBufferGetPlaneCount($0) >= 2 } ?? false
        if let img = capturedImage, hasYCbCr {
            CVPixelBufferLockBaseAddress(img, .readOnly)
        }
        defer {
            if let img = capturedImage, hasYCbCr {
                CVPixelBufferUnlockBaseAddress(img, .readOnly)
            }
        }

        let width = CVPixelBufferGetWidth(depthMap)
        let height = CVPixelBufferGetHeight(depthMap)
        guard let depthBase = CVPixelBufferGetBaseAddress(depthMap) else { return [] }
        let depthRowBytes = CVPixelBufferGetBytesPerRow(depthMap)

        let confBase = confidenceMap.flatMap { CVPixelBufferGetBaseAddress($0) }
        let confRowBytes = confidenceMap.map { CVPixelBufferGetBytesPerRow($0) } ?? 0

        // BiPlanar YCbCr camera image planes (identical sensor coordinate space as sceneDepth!)
        let lumaBase = hasYCbCr ? capturedImage.flatMap { CVPixelBufferGetBaseAddressOfPlane($0, 0) }?.assumingMemoryBound(to: UInt8.self) : nil
        let lumaW = hasYCbCr ? (capturedImage.map { CVPixelBufferGetWidthOfPlane($0, 0) } ?? 0) : 0
        let lumaH = hasYCbCr ? (capturedImage.map { CVPixelBufferGetHeightOfPlane($0, 0) } ?? 0) : 0
        let lumaStride = hasYCbCr ? (capturedImage.map { CVPixelBufferGetBytesPerRowOfPlane($0, 0) } ?? 0) : 0

        let chromaBase = hasYCbCr ? capturedImage.flatMap { CVPixelBufferGetBaseAddressOfPlane($0, 1) }?.assumingMemoryBound(to: UInt8.self) : nil
        let chromaW = hasYCbCr ? (capturedImage.map { CVPixelBufferGetWidthOfPlane($0, 1) } ?? 0) : 0
        let chromaH = hasYCbCr ? (capturedImage.map { CVPixelBufferGetHeightOfPlane($0, 1) } ?? 0) : 0
        let chromaStride = hasYCbCr ? (capturedImage.map { CVPixelBufferGetBytesPerRowOfPlane($0, 1) } ?? 0) : 0
        let canSampleRGB = (lumaBase != nil && chromaBase != nil && lumaW > 0 && lumaH > 0 && chromaW > 0 && chromaH > 0)

        @inline(__always)
        func sampleLuma(u: Float, v: Float) -> Int {
            guard let lPtr = lumaBase, lumaW > 0, lumaH > 0 else { return 0 }
            let lx = min(lumaW - 1, max(0, Int(u * Float(lumaW))))
            let ly = min(lumaH - 1, max(0, Int(v * Float(lumaH))))
            return Int(lPtr[ly * lumaStride + lx])
        }

        @inline(__always)
        func sampleRGB(u: Float, v: Float) -> (UInt8, UInt8, UInt8, Bool) {
            guard canSampleRGB, let lPtr = lumaBase, let cPtr = chromaBase else { return (0, 0, 0, false) }
            let lx = min(lumaW - 1, max(0, Int(u * Float(lumaW))))
            let ly = min(lumaH - 1, max(0, Int(v * Float(lumaH))))
            let cx = min(chromaW - 1, max(0, Int(u * Float(chromaW))))
            let cy = min(chromaH - 1, max(0, Int(v * Float(chromaH))))
            let yVal = Float(lPtr[ly * lumaStride + lx])
            let cb = Float(cPtr[cy * chromaStride + cx * 2]) - 128.0
            let cr = Float(cPtr[cy * chromaStride + cx * 2 + 1]) - 128.0
            let r = UInt8(max(0, min(255, Int((yVal + 1.402 * cr).rounded()))))
            let g = UInt8(max(0, min(255, Int((yVal - 0.344136 * cb - 0.714136 * cr).rounded()))))
            let b = UInt8(max(0, min(255, Int((yVal + 1.772 * cb).rounded()))))
            return (r, g, b, true)
        }

        @inline(__always)
        func depthAt(_ x: Int, _ y: Int) -> Float {
            depthBase.advanced(by: y * depthRowBytes).assumingMemoryBound(to: Float32.self)[x]
        }

        let fx = intrinsics[0][0]
        let fy = intrinsics[1][1]
        let cx = intrinsics[2][0]
        let cy = intrinsics[2][1]
        let imgW = Float(imageResolution.width)
        let imgH = Float(imageResolution.height)
        guard fx > 1, fy > 1, width > 2, height > 2 else { return [] }

        @inline(__always)
        func unprojectUV(u: Float, v: Float, d: Float) -> SIMD3<Float> {
            let px = u * imgW
            let py = v * imgH
            let xCam = (px - cx) * d / fx
            let yCam = -(py - cy) * d / fy
            let zCam = -d
            let world = worldFromCamera * SIMD4<Float>(xCam, yCam, zCam, 1.0)
            return SIMD3<Float>(world.x, world.y, world.z)
        }

        var out: [MeasuredPoint] = []
        out.reserveCapacity((width / 2) * (height / 2) / 2)

        // Uniform dense trunk corridor (12%..88% x 8%..92%, up to 4.5 m):
        // CRITICAL: Never create a sudden stride cliff at 3.1 m — standing 3.0 m from a Ø 80–130 cm tree
        // puts its front at 3.0 m and flanks at 3.4–3.8 m! Uniform stride-2 across the whole trunk depth
        // keeps both flanks equally dense so ROR never amputates a big tree in half.
        for y in Swift.stride(from: 2, to: height - 2, by: 2) {
            let depthRow = depthBase.advanced(by: y * depthRowBytes).assumingMemoryBound(to: Float32.self)
            let confRow = confBase?.advanced(by: y * confRowBytes).assumingMemoryBound(to: UInt8.self)
            let v = (Float(y) + 0.5) / Float(height)
            let inCenterV = v >= 0.08 && v <= 0.92

            for x in Swift.stride(from: 2, to: width - 2, by: 2) {
                let d = depthRow[x]
                guard d.isFinite, d >= 0.35, d <= 4.8 else { continue }

                let confRaw = confRow?[x] ?? 2
                guard let conf = DepthConfidence(rawValue: confRaw), conf >= .medium else { continue }

                let u = (Float(x) + 0.5) / Float(width)
                let inCenterCorridor = inCenterV && u >= 0.12 && u <= 0.88
                let denseAllowed = inCenterCorridor && conf == .high && d <= 4.5

                if !denseAllowed {
                    // Periphery / medium confidence: uniform stride 4 (no 16x cliff!)
                    guard ((x - 2) % 4 == 0) && ((y - 2) % 4 == 0) else { continue }
                }

                // 1-pixel and 2-pixel depth-ramp / comet-tail rejection (runs for ALL confidences, including .high!):
                // If this pixel sits partway down a monotonic depth ramp between a closer bark surface and deeper sky/background,
                // it is a dToF mixed-pixel artifact — drop it BEFORE it can paint a tail behind the trunk!
                let dL = depthRow[x - 1]
                let dR = depthRow[x + 1]
                let dU = depthAt(x, y - 1)
                let dD = depthAt(x, y + 1)
                let dL2 = depthRow[x - 2]
                let dR2 = depthRow[x + 2]
                let dU2 = depthAt(x, y - 2)
                let dD2 = depthAt(x, y + 2)

                let rampH = (dL < d - 0.12 && dR > d + 0.12) || (dR < d - 0.12 && dL > d + 0.12)
                    || (dL2 < d - 0.18 && dR2 > d + 0.18) || (dR2 < d - 0.18 && dL2 > d + 0.18)
                let rampV = (dU < d - 0.12 && dD > d + 0.12) || (dD < d - 0.12 && dU > d + 0.12)
                    || (dU2 < d - 0.18 && dD2 > d + 0.18) || (dD2 < d - 0.18 && dU2 > d + 0.18)
                if rampH || rampV { continue }

                if conf == .medium {
                    let maxJump = max(
                        max(abs(dL - d), abs(dR - d)),
                        max(abs(dU - d), abs(dD - d))
                    )
                    if maxJump > 0.22 { continue }
                }

                let (r, g, b, hasCol) = sampleRGB(u: u, v: v)
                let worldPos = unprojectUV(u: u, v: v, d: d)
                out.append(MeasuredPoint(
                    position: worldPos,
                    confidence: conf,
                    viewpointIndex: viewpointIndex,
                    red: r,
                    green: g,
                    blue: b,
                    hasColor: hasCol
                ))

                // Lightweight RGB-guided silhouette edge snapping (sub-pixel optical edge refinement):
                // ONLY fires when the pixel sits on a flat foreground bark shelf (opposite neighbor within 8 cm)
                // next to a sharp background drop (>= 0.45 m) — guarantees we snap to real bark, NEVER a depth ramp!
                if denseAllowed && canSampleRGB {
                    let edgeChecks: [(nx: Int, ny: Int, dn: Float, dOpp: Float)] = [
                        (x - 1, y, dL, dR), (x + 1, y, dR, dL), (x, y - 1, dU, dD), (x, y + 1, dD, dU)
                    ]
                    for check in edgeChecks {
                        guard (!check.dn.isFinite || (check.dn - d) >= 0.45),
                              check.dOpp.isFinite, abs(check.dOpp - d) <= 0.08 else { continue }
                        let nu = (Float(check.nx) + 0.5) / Float(width)
                        let nv = (Float(check.ny) + 0.5) / Float(height)
                        var prevL = sampleLuma(u: u, v: v)
                        var bestGrad = 0
                        var bestT: Float = 0.25
                        for step in 1...7 {
                            let t = Float(step) / 8.0
                            let su = u + (nu - u) * t
                            let sv = v + (nv - v) * t
                            let curL = sampleLuma(u: su, v: sv)
                            let grad = abs(curL - prevL)
                            if grad > bestGrad {
                                bestGrad = grad
                                bestT = max(0.08, t - 0.08)
                            }
                            prevL = curL
                        }
                        if bestGrad >= 18 {
                            let eu = u + (nu - u) * bestT
                            let ev = v + (nv - v) * bestT
                            let (er, eg, eb, eHasCol) = sampleRGB(u: eu, v: ev)
                            out.append(MeasuredPoint(
                                position: unprojectUV(u: eu, v: ev, d: d),
                                confidence: .high,
                                viewpointIndex: viewpointIndex,
                                red: er,
                                green: eg,
                                blue: eb,
                                hasColor: eHasCol
                            ))
                        }
                    }
                }
            }
        }
        return out
    }

    /// Extracts 7 gravity-aligned horizontal RGB/YCbCr + raw LiDAR scanline bands across 1.05–1.55 m
    /// (independent of phone tilt or portrait/landscape orientation) and estimates optical trunk width + center depth.
    private nonisolated static func extractRGBTrunkObservation(
        depthMap: CVPixelBuffer,
        confidenceMap: CVPixelBuffer?,
        capturedImage: CVPixelBuffer,
        intrinsics: simd_float3x3,
        imageResolution: CGSize,
        worldFromCamera: simd_float4x4,
        groundY: Float?,
        lockedAnchor: SIMD3<Float>?
    ) -> RGBTrunkObservation? {
        guard CVPixelBufferGetPlaneCount(capturedImage) >= 2 else { return nil }

        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        if let conf = confidenceMap { CVPixelBufferLockBaseAddress(conf, .readOnly) }
        defer { if let conf = confidenceMap { CVPixelBufferUnlockBaseAddress(conf, .readOnly) } }
        CVPixelBufferLockBaseAddress(capturedImage, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(capturedImage, .readOnly) }

        let dW = CVPixelBufferGetWidth(depthMap)
        let dH = CVPixelBufferGetHeight(depthMap)
        guard let dBase = CVPixelBufferGetBaseAddress(depthMap), dW > 4, dH > 4 else { return nil }
        let dStride = CVPixelBufferGetBytesPerRow(depthMap)
        let cBase = confidenceMap.flatMap { CVPixelBufferGetBaseAddress($0) }
        let cStride = confidenceMap.map { CVPixelBufferGetBytesPerRow($0) } ?? 0

        guard let lumaPtr = CVPixelBufferGetBaseAddressOfPlane(capturedImage, 0)?.assumingMemoryBound(to: UInt8.self),
              let chromaPtr = CVPixelBufferGetBaseAddressOfPlane(capturedImage, 1)?.assumingMemoryBound(to: UInt8.self) else {
            return nil
        }
        let lumaW = CVPixelBufferGetWidthOfPlane(capturedImage, 0)
        let lumaH = CVPixelBufferGetHeightOfPlane(capturedImage, 0)
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(capturedImage, 0)
        let chromaW = CVPixelBufferGetWidthOfPlane(capturedImage, 1)
        let chromaH = CVPixelBufferGetHeightOfPlane(capturedImage, 1)
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(capturedImage, 1)
        guard lumaW > 16, lumaH > 16, chromaW > 8, chromaH > 8 else { return nil }

        let fx = intrinsics[0][0]
        let fy = intrinsics[1][1]
        let cx = intrinsics[2][0]
        let cy = intrinsics[2][1]
        let imgW = Float(imageResolution.width)
        let imgH = Float(imageResolution.height)
        guard fx > 1, fy > 1, imgW > 1, imgH > 1 else { return nil }

        let camPos = SIMD3<Float>(worldFromCamera.columns.3.x, worldFromCamera.columns.3.y, worldFromCamera.columns.3.z)
        let camForward = simd_normalize(SIMD3<Float>(-worldFromCamera.columns.2.x, -worldFromCamera.columns.2.y, -worldFromCamera.columns.2.z))
        let gravityUp = SIMD3<Float>(0, 1, 0)

        // Aim direction toward target stem (or reticle forward) projected horizontally for gravity-perpendicular cross-trunk fan
        let baseAimDir: SIMD3<Float> = {
            if let anchor = lockedAnchor {
                let v = anchor - camPos
                if simd_length(v) > 0.45 { return simd_normalize(v) }
            }
            return camForward
        }()
        let horizForward = SIMD3<Float>(baseAimDir.x, 0, baseAimDir.z)
        guard simd_length(horizForward) > 0.25 else { return nil }
        let unitHorizFwd = simd_normalize(horizForward)
        let worldRight = simd_normalize(simd_cross(unitHorizFwd, gravityUp))
        let camFromWorld = worldFromCamera.inverse

        // Estimate nominal target distance for computing world heights of the 7 horizontal scanlines
        let nominalDist: Float = {
            if let anchor = lockedAnchor {
                let d = hypot(anchor.x - camPos.x, anchor.z - camPos.z)
                if d >= 0.5 && d <= 4.6 { return d }
            }
            let midD = dBase.advanced(by: (dH / 2) * dStride).assumingMemoryBound(to: Float32.self)[dW / 2]
            return (midD.isFinite && midD >= 0.5 && midD <= 4.6) ? midD : 2.5
        }()

        // 7 heights spanning 1.05..1.55 m above ground (when groundY is known), or ±0.25 m around camera aim height
        let bandHeightsRelGround: [Double] = [1.05, 1.13, 1.21, 1.30, 1.38, 1.46, 1.55]
        let baseY: Float = groundY ?? (camPos.y + baseAimDir.y * nominalDist - 1.30)

        let sampleCount = 180
        let halfSpanRad: Double = 24.0 * .pi / 180.0
        var bands: [RGBHorizontalBand] = []
        bands.reserveCapacity(bandHeightsRelGround.count)

        for hRel in bandHeightsRelGround {
            let worldY = baseY + Float(hRel)
            let bandCenterWorld = SIMD3<Float>(
                camPos.x + unitHorizFwd.x * nominalDist,
                worldY,
                camPos.z + unitHorizFwd.z * nominalDist
            )
            let bandCenterRay = simd_normalize(bandCenterWorld - camPos)

            var samples: [RGBProfileSample] = []
            samples.reserveCapacity(sampleCount)

            for i in 0..<sampleCount {
                let frac = Double(i) / Double(sampleCount - 1)
                let ang = -halfSpanRad + frac * (2.0 * halfSpanRad)
                // Horizontal ray sweep strictly perpendicular to gravity!
                let rayWorld = simd_normalize(
                    bandCenterRay * Float(cos(ang)) + worldRight * Float(sin(ang))
                )
                let rayCam4 = camFromWorld * SIMD4<Float>(rayWorld.x, rayWorld.y, rayWorld.z, 0.0)
                let zCam = -rayCam4.z
                guard zCam > 0.1 else { continue }
                let px = (rayCam4.x / zCam) * fx + cx
                let py = (-rayCam4.y / zCam) * fy + cy
                let u = px / imgW
                let v = py / imgH
                guard u >= 0.01 && u <= 0.99 && v >= 0.01 && v <= 0.99 else { continue }

                let lx = min(lumaW - 1, max(0, Int(u * Float(lumaW))))
                let ly = min(lumaH - 1, max(0, Int(v * Float(lumaH))))
                let chX = min(chromaW - 1, max(0, Int(u * Float(chromaW))))
                let chY = min(chromaH - 1, max(0, Int(v * Float(chromaH))))

                let yVal = Float(lumaPtr[ly * lumaStride + lx])
                let cbVal = Float(chromaPtr[chY * chromaStride + chX * 2]) - 128.0
                let crVal = Float(chromaPtr[chY * chromaStride + chX * 2 + 1]) - 128.0

                let dx = min(dW - 1, max(0, Int(u * Float(dW))))
                let dy = min(dH - 1, max(0, Int(v * Float(dH))))
                let depthVal = dBase.advanced(by: dy * dStride).assumingMemoryBound(to: Float32.self)[dx]
                let confRaw = cBase?.advanced(by: dy * cStride).assumingMemoryBound(to: UInt8.self)[dx] ?? 2
                let conf = DepthConfidence(rawValue: confRaw) ?? .low

                samples.append(RGBProfileSample(
                    angleRad: ang,
                    luma: yVal,
                    cb: cbVal,
                    cr: crVal,
                    depthMeters: depthVal,
                    confidence: conf
                ))
            }

            if samples.count >= 45 {
                bands.append(RGBHorizontalBand(
                    heightMeters: hRel,
                    centerRayWorld: bandCenterRay,
                    rightAxisWorld: worldRight,
                    samples: samples
                ))
            }
        }

        return RGBTrunkSilhouetteEstimator.estimate(
            bands: bands,
            cameraPositionWorld: camPos
        )
    }

    // MARK: - Live World-Registered Point Cloud + Mandatory Virtual Cylinder & Measurement Ring

    private func updatePointCloudOverlay(points: [MeasuredPoint]) {
        guard !points.isEmpty else {
            pointCloudNode.geometry = nil
            return
        }

        var positions: [SIMD3<Float>] = []
        var colors: [SIMD4<Float>] = []
        positions.reserveCapacity(points.count)
        colors.reserveCapacity(points.count)

        for p in points {
            positions.append(p.position)
            if p.confidence == .high {
                // Translucent emerald green for reliable measured LiDAR returns
                colors.append(SIMD4<Float>(0.16, 0.85, 0.45, 0.72))
            } else {
                // Amber for medium confidence measured returns
                colors.append(SIMD4<Float>(0.98, 0.70, 0.18, 0.55))
            }
        }

        let posData = positions.withUnsafeBytes { Data($0) }
        let colData = colors.withUnsafeBytes { Data($0) }

        let vertexSource = SCNGeometrySource(
            data: posData,
            semantic: .vertex,
            vectorCount: positions.count,
            usesFloatComponents: true,
            componentsPerVector: 3,
            bytesPerComponent: MemoryLayout<Float>.size,
            dataOffset: 0,
            dataStride: MemoryLayout<SIMD3<Float>>.stride
        )
        let colorSource = SCNGeometrySource(
            data: colData,
            semantic: .color,
            vectorCount: colors.count,
            usesFloatComponents: true,
            componentsPerVector: 4,
            bytesPerComponent: MemoryLayout<Float>.size,
            dataOffset: 0,
            dataStride: MemoryLayout<SIMD4<Float>>.stride
        )

        let indices = (0..<Int32(positions.count)).map { $0 }
        let idxData = indices.withUnsafeBytes { Data($0) }
        let element = SCNGeometryElement(
            data: idxData,
            primitiveType: .point,
            primitiveCount: positions.count,
            bytesPerIndex: MemoryLayout<Int32>.size
        )
        element.pointSize = 5.0
        element.minimumPointScreenSpaceRadius = 2.0
        element.maximumPointScreenSpaceRadius = 7.0

        let geom = SCNGeometry(sources: [vertexSource, colorSource], elements: [element])
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.isDoubleSided = true
        geom.materials = [mat]

        pointCloudNode.geometry = geom
    }

    private func updateLiveCylinderAndRing(fit: TrunkFitResult) {
        guard fit.isValid,
              let base = fit.stemBaseWorld,
              let axis = fit.stemAxisWorld,
              let slice = fit.slice,
              let cylHeight = fit.fittedCylinderHeightMeters,
              let measHeight = fit.actualMeasurementHeightMeters else {
            cylinderNode.isHidden = true
            ringNode.isHidden = true
            labelNode.isHidden = true
            return
        }

        let targetRadius = slice.radiusMeters
        let targetAxis = simd_normalize(axis)
        let alpha: Float = 0.35

        let renderBase: SIMD3<Float>
        let renderAxis: SIMD3<Float>
        let renderRadius: Double
        let renderMeasHeight: Double

        if let pb = smoothedBase, let pa = smoothedAxis, let pr = smoothedRadius, let ph = smoothedMeasHeight,
           simd_distance(pb, base) < 0.85 {
            renderBase = simd_mix(pb, base, SIMD3<Float>(repeating: alpha))
            renderAxis = simd_normalize(simd_mix(pa, targetAxis, SIMD3<Float>(repeating: alpha)))
            renderRadius = pr + (targetRadius - pr) * Double(alpha)
            renderMeasHeight = ph + (measHeight - ph) * Double(alpha)
        } else {
            renderBase = base
            renderAxis = targetAxis
            renderRadius = targetRadius
            renderMeasHeight = measHeight
        }
        smoothedBase = renderBase
        smoothedAxis = renderAxis
        smoothedRadius = renderRadius
        smoothedMeasHeight = renderMeasHeight

        let radius = CGFloat(renderRadius)
        let height = CGFloat(cylHeight)

        // 1. Semitransparent virtual fitted cylinder (distinct cyan tint so user never mistakes it for scanned points!)
        let cyl = SCNCylinder(radius: radius, height: height)
        cyl.radialSegmentCount = 36
        let cylMat = SCNMaterial()
        cylMat.lightingModel = .constant
        cylMat.diffuse.contents = UIColor(red: 0.10, green: 0.72, blue: 0.95, alpha: 0.20)
        cylMat.isDoubleSided = true
        cylMat.writesToDepthBuffer = false
        cyl.materials = [cylMat]

        let cylCenter = renderBase + renderAxis * Float(cylHeight * 0.5)
        let alignQuat = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: renderAxis)
        cylinderNode.geometry = cyl
        cylinderNode.simdPosition = cylCenter
        cylinderNode.simdOrientation = alignQuat
        cylinderNode.isHidden = false

        // 2. Highlighted measurement ring at the EXACT fitted measurement height!
        let ring = SCNTorus(ringRadius: radius + 0.008, pipeRadius: 0.014)
        ring.ringSegmentCount = 48
        ring.pipeSegmentCount = 12
        let ringMat = SCNMaterial()
        ringMat.lightingModel = .constant
        ringMat.diffuse.contents = fit.sstThresholdWarning != nil
            ? UIColor.systemOrange
            : UIColor(red: 1.0, green: 0.82, blue: 0.12, alpha: 0.95)
        ring.materials = [ringMat]

        let ringPos = renderBase + renderAxis * Float(renderMeasHeight)
        ringNode.geometry = ring
        ringNode.simdPosition = ringPos
        ringNode.simdOrientation = alignQuat
        ringNode.isHidden = false

        // 3. Floating AR callout badge anchored directly on the tree above the measurement ring!
        updateTreeCalloutLabel(
            fit: fit,
            ringPosition: ringPos,
            stemAxis: renderAxis,
            radiusMeters: Float(renderRadius)
        )
    }

    private func updateLabelPositionOnly(for fit: TrunkFitResult) {
        guard !labelNode.isHidden,
              let base = smoothedBase ?? fit.stemBaseWorld,
              let axis = smoothedAxis ?? fit.stemAxisWorld,
              let radius = smoothedRadius ?? fit.slice?.radiusMeters,
              let measHeight = smoothedMeasHeight ?? fit.actualMeasurementHeightMeters else { return }
        let ringPos = base + simd_normalize(axis) * Float(measHeight)
        positionTreeLabel(ringPosition: ringPos, stemAxis: simd_normalize(axis), radiusMeters: Float(radius))
    }

    private func positionTreeLabel(ringPosition: SIMD3<Float>, stemAxis: SIMD3<Float>, radiusMeters: Float) {
        let camPos: SIMD3<Float> = {
            if let t = arView?.session.currentFrame?.camera.transform {
                return SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
            }
            return SIMD3<Float>(0, ringPosition.y, 0)
        }()
        let horizToCam = SIMD3<Float>(camPos.x - ringPosition.x, 0, camPos.z - ringPosition.z)
        let distToCam = simd_length(horizToCam)
        let dirToCam = distToCam > 0.05 ? (horizToCam / distToCam) : SIMD3<Float>(0, 0, 1)

        // Float 22 cm above the measurement ring and 9 cm in front of the bark toward the camera
        labelNode.simdPosition = ringPosition + stemAxis * 0.22 + dirToCam * (radiusMeters + 0.09)

        // Distance-adaptive physical width so text stays sharp from 1.2 m to 4.8 m
        let desiredWidth = max(0.24, min(0.56, distToCam * 0.145))
        let scale = desiredWidth / 0.36
        labelNode.simdScale = SIMD3<Float>(repeating: scale)
    }

    private func updateTreeCalloutLabel(
        fit: TrunkFitResult,
        ringPosition: SIMD3<Float>,
        stemAxis: SIMD3<Float>,
        radiusMeters: Float
    ) {
        guard fit.isValid, let circ = fit.circumferenceCm, let diam = fit.diameterCm else {
            labelNode.isHidden = true
            return
        }

        let circInt = Int(circ.rounded())
        let uncStr = fit.uncertaintyCm.map { "±\(Int($0.rounded())) cm" } ?? ""
        let diamStr = String(format: "Ø %.1f cm", diam).replacingOccurrences(of: ".", with: ",")
        let heightStr = fit.actualMeasurementHeightMeters.map { String(format: "%.2f m", $0).replacingOccurrences(of: ".", with: ",") } ?? "1,30 m"
        let covInt = Int(fit.angularCoverageDegrees.rounded())
        let hasRGB = (fit.rgbObservation?.bothEdgesDepthVerified == true && (fit.rgbObservation?.confidence ?? 0) >= 0.85)
        let isSSTWarn = (fit.sstThresholdWarning != nil)

        let signature = "\(circInt)|\(uncStr)|\(diamStr)|\(heightStr)|\(covInt)|\(fit.confidencePercent)|\(hasRGB)|\(isSSTWarn)"
        if signature != lastRenderedLabelSignature {
            lastRenderedLabelSignature = signature
            let image = Self.renderTreeBadgeImage(
                circumferenceCm: circInt,
                uncertaintyText: uncStr,
                diameterText: diamStr,
                heightText: heightStr,
                coverageDegrees: covInt,
                confidencePercent: fit.confidencePercent,
                hasLeadingRGB: hasRGB,
                isSSTWarning: isSSTWarn
            )
            let plane = SCNPlane(width: 0.36, height: 0.155)
            plane.cornerRadius = 0.024
            let mat = SCNMaterial()
            mat.lightingModel = .constant
            mat.diffuse.contents = image
            mat.isDoubleSided = true
            mat.writesToDepthBuffer = false
            mat.readsFromDepthBuffer = false
            plane.materials = [mat]
            labelNode.geometry = plane
        }

        positionTreeLabel(ringPosition: ringPosition, stemAxis: stemAxis, radiusMeters: radiusMeters)
        labelNode.isHidden = false
    }

    private static func renderTreeBadgeImage(
        circumferenceCm: Int,
        uncertaintyText: String,
        diameterText: String,
        heightText: String,
        coverageDegrees: Int,
        confidencePercent: Int,
        hasLeadingRGB: Bool,
        isSSTWarning: Bool
    ) -> UIImage {
        let size = CGSize(width: 560, height: 240)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 6, dy: 6)
            let bgPath = UIBezierPath(roundedRect: rect, cornerRadius: 34)

            // Frosted dark forest-slate background
            UIColor(red: 0.07, green: 0.13, blue: 0.11, alpha: 0.90).setFill()
            bgPath.fill()

            let accentColor = isSSTWarning
                ? UIColor.systemOrange
                : UIColor(red: 0.24, green: 0.85, blue: 0.50, alpha: 1.0)
            accentColor.withAlphaComponent(0.95).setStroke()
            bgPath.lineWidth = 6
            bgPath.stroke()

            // Top status badge line
            let sensorTag = hasLeadingRGB ? "RGB+LiDAR" : "3D LiDAR"
            let statusStr = isSSTWarning
                ? "⚠ BÄSTA · \(confidencePercent)% · NÄRA SST-GRÄNS"
                : "✓ BÄSTA PASSNING · \(confidencePercent)% · \(sensorTag)"
            let statusAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 22, weight: .bold),
                .foregroundColor: accentColor
            ]
            (statusStr as NSString).draw(at: CGPoint(x: 32, y: 24), withAttributes: statusAttrs)

            // Main circumference headline
            let mainText = "\(circumferenceCm) cm"
            let mainAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 74, weight: .heavy),
                .foregroundColor: UIColor.white
            ]
            let mainSize = (mainText as NSString).size(withAttributes: mainAttrs)
            (mainText as NSString).draw(at: CGPoint(x: 32, y: 60), withAttributes: mainAttrs)

            if !uncertaintyText.isEmpty {
                let uncAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 34, weight: .semibold),
                    .foregroundColor: UIColor(white: 0.82, alpha: 1.0)
                ]
                (uncertaintyText as NSString).draw(
                    at: CGPoint(x: 32 + mainSize.width + 16, y: 94),
                    withAttributes: uncAttrs
                )
            }

            // Bottom detail line: Ø diameter · height · angular coverage
            let detailStr = "\(diameterText)   ·   Höjd \(heightText)   ·   \(coverageDegrees)°"
            let detailAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 28, weight: .semibold),
                .foregroundColor: UIColor(white: 0.90, alpha: 1.0)
            ]
            (detailStr as NSString).draw(at: CGPoint(x: 32, y: 168), withAttributes: detailAttrs)
        }
    }
}
