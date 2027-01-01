import ARKit
import AVFoundation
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

    public init(
        id: UUID = UUID(),
        capturedAt: Date = Date(),
        measuredPoints: [MeasuredPoint],
        fit: TrunkFitResult,
        scanDurationSeconds: Double,
        timeToFirstEstimateSeconds: Double?
    ) {
        self.id = id
        self.capturedAt = capturedAt
        self.measuredPoints = measuredPoints
        self.fit = fit
        self.scanDurationSeconds = scanDurationSeconds
        self.timeToFirstEstimateSeconds = timeToFirstEstimateSeconds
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
    @Published private(set) var currentFit: TrunkFitResult
    @Published private(set) var pointCount: Int = 0
    @Published private(set) var viewpointCount: Int = 0
    @Published private(set) var walkedDistanceMeters: Double = 0
    @Published private(set) var elapsedSeconds: Double = 0
    @Published private(set) var timeToFirstEstimateSeconds: Double?
    @Published var heightMode: MeasurementHeightMode = .dbh130cm {
        didSet {
            heightModeSnapshot = heightMode
            triggerRefitNow()
        }
    }
    @Published var minFilterDiameterCm: Double? = TrunkFittingEngine.Config.defaultLowerFilterDiameterCm {
        didSet {
            minFilterDiameterCmSnapshot = minFilterDiameterCm
            triggerRefitNow()
        }
    }

    // SceneKit overlay nodes attached to the live ARSCNView scene
    weak var arView: ARSCNView?
    private let overlayRootNode = SCNNode()
    private var pointCloudNode = SCNNode()
    private var cylinderNode = SCNNode()
    private var ringNode = SCNNode()

    // Background processing state (decoupled from 60fps AR render thread!)
    private let processingQueue = DispatchQueue(label: "se.perun.rst.lidar.processing", qos: .userInitiated)
    private var accumulator = VoxelPointAccumulator(voxelSizeMeters: 0.015, maxPoints: 250_000)
    private var lastSampleTime: TimeInterval = 0
    private nonisolated(unsafe) var lastQueuedSampleTime: TimeInterval = 0
    private var lastFitTime: TimeInterval = 0
    private var lastPoseTimestamp: TimeInterval = 0
    private var lastCameraTransform: simd_float4x4?
    private var trackingNormalSince: TimeInterval?
    private var lockedTargetAnchor: SIMD3<Float>?
    private var isFittingInFlight = false
    private var scanStartedAt: Date = Date()
    private var latestRayOrigin = SIMD3<Float>(0, 1.3, 0)
    private var latestRayDirection = SIMD3<Float>(0, 0, -1)
    private var elapsedTimer: Timer?

    // Visual stabilization state for live AR cylinder & ring (prevents sudden jumps & 1-frame dropouts)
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
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
            config.frameSemantics.insert(.smoothedSceneDepth)
        } else if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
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
        motionWarning = nil
        consecutiveInvalidAfterLock = 0
        smoothedBase = nil
        smoothedAxis = nil
        smoothedRadius = nil
        smoothedMeasHeight = nil
        pointCloudNode.geometry = nil
        cylinderNode.isHidden = true
        ringNode.isHidden = true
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
    }

    private func resetAccumulator() {
        processingQueue.async { [weak self] in
            self?.accumulator.reset()
            self?.lastSampleTime = 0
            self?.lastQueuedSampleTime = 0
            self?.lastFitTime = 0
            self?.lastPoseTimestamp = 0
            self?.lastCameraTransform = nil
            self?.trackingNormalSince = nil
            self?.lockedTargetAnchor = nil
            self?.isFittingInFlight = false
        }
    }

    /// Snapshot current scan for Finish acceptance or on-demand 2D/3D review,
    /// classifying every measured point into ASPRS Tree / Ground / LowVeg / Unclassified.
    func snapshotCompletedScan() async -> CompletedLiDARScan {
        let fitSnapshot = currentFit
        let points: [MeasuredPoint] = await withCheckedContinuation { cont in
            processingQueue.async { [weak self] in
                let raw = self?.accumulator.allMeasuredPoints() ?? []
                let classified = TrunkFittingEngine.classifyPoints(raw, using: fitSnapshot)
                cont.resume(returning: classified)
            }
        }
        return CompletedLiDARScan(
            capturedAt: Date(),
            measuredPoints: points,
            fit: fitSnapshot,
            scanDurationSeconds: elapsedSeconds,
            timeToFirstEstimateSeconds: timeToFirstEstimateSeconds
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

            // IMU-fused camera motion gate: measure angular & linear velocity between poses so fast whip-pans
            // never smear depth frames across the unified 3D point cloud while walking around a tree!
            var isMovingTooFast = false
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

                    if angularSpeed > 1.25 || linearSpeed > 1.65 {
                        isMovingTooFast = true
                    }
                }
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

            if !isMovingTooFast {
                let extracted = Self.unprojectDepthFrame(
                    depthMap: depthMap,
                    confidenceMap: confidenceMap,
                    capturedImage: capturedImage,
                    intrinsics: intrinsics,
                    imageResolution: imageRes,
                    worldFromCamera: worldFromCamera,
                    viewpointIndex: vpIndex
                )
                self.accumulator.append(extracted)
            }

            let displayPts = self.accumulator.displayPoints(maxCount: 12_000)
            let totalCount = self.accumulator.pointCount
            let vpCount = self.accumulator.independentViewpointCount
            let walkedMeters = self.accumulator.walkedDistanceMeters

            // Refit asynchronously ~every 0.45s
            var newFit: TrunkFitResult?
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
                    heightMode: mode,
                    config: TrunkFittingEngine.Config(minFilterDiameterCm: minFilter)
                )
                // Once we have a valid trunk fit, lock/refine the world-space stem anchor so walking
                // around the tree (even if the camera dips briefly over roots) stays locked on this tree!
                if candidateFit.isValid, let base = candidateFit.stemBaseWorld, let axis = candidateFit.stemAxisWorld {
                    let stemMid = base + axis * 1.1
                    if let prev = self.lockedTargetAnchor {
                        self.lockedTargetAnchor = simd_mix(prev, stemMid, SIMD3<Float>(repeating: 0.35))
                    } else {
                        self.lockedTargetAnchor = stemMid
                    }
                }
                newFit = candidateFit
                self.isFittingInFlight = false
            }

            let fastHint: String? = isMovingTooFast ? "Rör dig något lugnare för skarp sammanslagning." : nil

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.trackingWarning = nil
                self.motionWarning = fastHint
                self.pointCount = totalCount
                self.viewpointCount = vpCount
                self.walkedDistanceMeters = walkedMeters
                self.updatePointCloudOverlay(points: displayPts)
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

        // Anti-flicker hysteresis: if we already have a solid valid lock, tolerate up to 2 brief
        // transient refit misses while stepping over roots/twigs before clearing the HUD/ring.
        if !fit.isValid && currentFit.isValid {
            if case .belowMinimumDiameterFilter = fit.guidance {
                // User changed filter — show immediately!
                consecutiveInvalidAfterLock = 0
            } else if consecutiveInvalidAfterLock < 2 {
                consecutiveInvalidAfterLock += 1
                return
            }
        }

        if fit.isValid {
            consecutiveInvalidAfterLock = 0
        } else {
            smoothedBase = nil
            smoothedAxis = nil
            smoothedRadius = nil
            smoothedMeasHeight = nil
        }

        currentFit = fit
        if fit.isValid && timeToFirstEstimateSeconds == nil {
            timeToFirstEstimateSeconds = Date().timeIntervalSince(scanStartedAt)
        }
        updateLiveCylinderAndRing(fit: fit)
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
    }
}
