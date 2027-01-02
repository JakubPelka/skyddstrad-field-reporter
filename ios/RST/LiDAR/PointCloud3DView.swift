import RSTLiDARCore
import SceneKit
import SwiftUI

/// Color rendering mode for the 3D point-cloud viewer.
enum PointCloudColorMode: String, CaseIterable, Identifiable {
    case rgb = "RGB"
    case classification = "Klass"
    case confidence = "Kvalitet"

    var id: String { rawValue }
}

/// Seamless in-place switcher between 3D point cloud and 2D transverse cross-section slice
/// (no need to dismiss and reopen sheets when hopping between 3D ↔ 2D).
enum LiDARInspectorMode {
    case slice2D
    case pointCloud3D
}

struct LiDARScanInspectorSheet: View {
    let scan: CompletedLiDARScan
    let sessionCache: ScanSessionCache
    let existingLASURL: URL?
    @State private var mode: LiDARInspectorMode

    init(
        scan: CompletedLiDARScan,
        sessionCache: ScanSessionCache,
        initialMode: LiDARInspectorMode = .pointCloud3D,
        existingLASURL: URL? = nil
    ) {
        self.scan = scan
        self.sessionCache = sessionCache
        self.existingLASURL = existingLASURL
        _mode = State(initialValue: initialMode)
    }

    var body: some View {
        switch mode {
        case .pointCloud3D:
            PointCloud3DView(
                scan: scan,
                sessionCache: sessionCache,
                existingLASURL: existingLASURL,
                onOpen2D: { mode = .slice2D }
            )
        case .slice2D:
            CrossSection2DView(
                scan: scan,
                sessionCache: sessionCache,
                onOpen3D: { mode = .pointCloud3D }
            )
        }
    }
}

/// On-demand interactive 3D point-cloud + fitted virtual cylinder + exact 2D slice plane viewer (Issue #8 §3).
/// Consumes the EXACT same measured cloud, fitted stem axis/cylinder, and measurement height as `CrossSection2DView`.
struct PointCloud3DView: View {
    let scan: CompletedLiDARScan
    let sessionCache: ScanSessionCache
    let onOpen2D: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    @State private var showPointCloud = true
    @State private var showCylinder = true
    @State private var showSliceRing = true
    @State private var stemOnly = false
    @State private var colorMode: PointCloudColorMode
    @State private var resetTrigger = UUID()
    @State private var lasURL: URL?

    private let hasRGBColors: Bool
    private let stemPointCount: Int
    private let groundPointCount: Int

    init(
        scan: CompletedLiDARScan,
        sessionCache: ScanSessionCache,
        existingLASURL: URL? = nil,
        onOpen2D: (() -> Void)? = nil
    ) {
        self.scan = scan
        self.sessionCache = sessionCache
        self.onOpen2D = onOpen2D
        let rgb = scan.measuredPoints.contains(where: \.hasColor)
        self.hasRGBColors = rgb
        self.stemPointCount = scan.measuredPoints.reduce(0) { $0 + ($1.classification == .stem ? 1 : 0) }
        self.groundPointCount = scan.measuredPoints.reduce(0) { $0 + ($1.classification == .ground ? 1 : 0) }
        _colorMode = State(initialValue: rgb ? .rgb : .classification)
        _lasURL = State(initialValue: existingLASURL)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                SceneKitPointCloudContainer(
                    scan: scan,
                    showPointCloud: showPointCloud,
                    showCylinder: showCylinder,
                    showSliceRing: showSliceRing,
                    stemOnly: stemOnly,
                    colorMode: colorMode,
                    resetTrigger: resetTrigger
                )
                .ignoresSafeArea(edges: .horizontal)

                VStack(spacing: 10) {
                    // Color mode picker (RGB / Tree-vs-NonTree Class / Depth Confidence) + Stem-only filter
                    HStack(spacing: 8) {
                        Picker("Färgläge", selection: $colorMode) {
                            ForEach(PointCloudColorMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .disabled(!showPointCloud)

                        if stemPointCount > 0 {
                            Toggle("Endast stam", isOn: $stemOnly)
                                .toggleStyle(.button)
                                .font(.caption.weight(.semibold))
                                .tint(.green)
                        }
                    }

                    if colorMode == .classification && showPointCloud {
                        HStack(spacing: 12) {
                            classLegendDot(color: Color(red: 0.16, green: 0.85, blue: 0.45), label: "Stam (\(stemPointCount))")
                            classLegendDot(color: Color(red: 0.72, green: 0.52, blue: 0.34), label: "Mark (\(groundPointCount))")
                            classLegendDot(color: Color(red: 0.90, green: 0.68, blue: 0.28), label: "Sly")
                            classLegendDot(color: Color(red: 0.55, green: 0.60, blue: 0.68), label: "Övrigt")
                            Spacer()
                        }
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 10) {
                        Toggle("Punktmoln", isOn: $showPointCloud)
                            .toggleStyle(.button)
                            .font(.caption.weight(.semibold))
                        Toggle("Cylinder", isOn: $showCylinder)
                            .toggleStyle(.button)
                            .font(.caption.weight(.semibold))
                        Toggle("Mätplan", isOn: $showSliceRing)
                            .toggleStyle(.button)
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Button {
                            resetTrigger = UUID()
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Återställ vy")
                    }

                    HStack {
                        Text("\(scan.measuredPoints.count) pkt · \(hasRGBColors ? "LAS 1.2 RGB+Klass" : "LAS 1.2 Klass")")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let lasURL {
                            ShareLink(item: lasURL) {
                                Label("Dela LAS", systemImage: "square.and.arrow.up")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                        } else {
                            Button("Exportera LAS") {
                                Task {
                                    let fmt = DateFormatter()
                                    fmt.locale = Locale(identifier: "en_US_POSIX")
                                    fmt.dateFormat = "yyyyMMdd_HHmmss"
                                    lasURL = try? await sessionCache.writeWorkingLAS(
                                        points: scan.measuredPoints,
                                        filename: "SkyddsvardaTrad_LiDAR_\(fmt.string(from: scan.capturedAt)).las"
                                    )
                                }
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .padding(14)
                .background(Color(.systemGroupedBackground))
            }
            .navigationTitle("3D Punktmoln & Cylinder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Stäng") { dismiss() }
                }
                if let onOpen2D {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            onOpen2D()
                        } label: {
                            Label("2D Snitt", systemImage: "circle.dashed")
                        }
                    }
                }
            }
        }
    }

    private func classLegendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
        }
    }
}

private struct SceneKitPointCloudContainer: UIViewRepresentable {
    let scan: CompletedLiDARScan
    let showPointCloud: Bool
    let showCylinder: Bool
    let showSliceRing: Bool
    let stemOnly: Bool
    let colorMode: PointCloudColorMode
    let resetTrigger: UUID

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var lastResetTrigger = UUID()
        var lastColorMode: PointCloudColorMode?
        var lastStemOnly: Bool?
        var cloudNode: SCNNode?
        var cylinderNode: SCNNode?
        var ringNode: SCNNode?
        var cameraNode: SCNNode?
        var targetCenter = SIMD3<Float>(0, 1.0, 0)
    }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        view.backgroundColor = UIColor(red: 0.08, green: 0.10, blue: 0.12, alpha: 1.0)
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = true
        view.antialiasingMode = .multisampling2X

        let scene = SCNScene()
        view.scene = scene

        // Center point cloud around stem base (or cloud centroid) for natural orbit camera control
        let center: SIMD3<Float>
        if let base = scan.fit.stemBaseWorld, let axis = scan.fit.stemAxisWorld {
            center = base + axis * Float((scan.fit.actualMeasurementHeightMeters ?? 1.0))
        } else if !scan.measuredPoints.isEmpty {
            var sum = SIMD3<Float>(0, 0, 0)
            for p in scan.measuredPoints { sum += p.position }
            center = sum / Float(scan.measuredPoints.count)
        } else {
            center = SIMD3<Float>(0, 0, 0)
        }
        context.coordinator.targetCenter = center

        // 1. Measured point cloud node (actual LiDAR points ONLY!)
        let cloudNode = SCNNode()
        cloudNode.geometry = buildPointCloudGeometry(
            points: scan.measuredPoints,
            offset: center,
            colorMode: colorMode,
            stemOnly: stemOnly
        )
        scene.rootNode.addChildNode(cloudNode)
        context.coordinator.cloudNode = cloudNode
        context.coordinator.lastColorMode = colorMode
        context.coordinator.lastStemOnly = stemOnly

        // 2. Fitted virtual cylinder & measurement ring (EXACT same parameters as 2D slice!)
        if let base = scan.fit.stemBaseWorld,
           let axis = scan.fit.stemAxisWorld,
           let slice = scan.fit.slice,
           let cylH = scan.fit.fittedCylinderHeightMeters,
           let measH = scan.fit.actualMeasurementHeightMeters {
            let alignQuat = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: simd_normalize(axis))
            let radius = CGFloat(slice.radiusMeters)

            let cyl = SCNCylinder(radius: radius, height: CGFloat(cylH))
            cyl.radialSegmentCount = 36
            let cylMat = SCNMaterial()
            cylMat.lightingModel = .constant
            cylMat.diffuse.contents = UIColor(red: 0.15, green: 0.78, blue: 0.98, alpha: 0.24)
            cylMat.isDoubleSided = true
            cylMat.writesToDepthBuffer = false
            cyl.materials = [cylMat]

            let cylNode = SCNNode(geometry: cyl)
            cylNode.simdPosition = (base + axis * Float(cylH * 0.5)) - center
            cylNode.simdOrientation = alignQuat
            scene.rootNode.addChildNode(cylNode)
            context.coordinator.cylinderNode = cylNode

            let ring = SCNTorus(ringRadius: radius + 0.01, pipeRadius: 0.016)
            ring.ringSegmentCount = 48
            let ringMat = SCNMaterial()
            ringMat.lightingModel = .constant
            ringMat.diffuse.contents = UIColor(red: 1.0, green: 0.82, blue: 0.12, alpha: 0.98)
            ring.materials = [ringMat]

            let ringNode = SCNNode(geometry: ring)
            ringNode.simdPosition = (base + axis * Float(measH)) - center
            ringNode.simdOrientation = alignQuat
            scene.rootNode.addChildNode(ringNode)
            context.coordinator.ringNode = ringNode
        }

        // Camera positioned nicely 3.0 m away looking at center
        let camNode = SCNNode()
        camNode.camera = SCNCamera()
        camNode.camera?.zNear = 0.05
        camNode.camera?.zFar = 50.0
        camNode.simdPosition = SIMD3<Float>(0, 0.6, 3.0)
        camNode.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(camNode)
        view.pointOfView = camNode
        context.coordinator.cameraNode = camNode
        context.coordinator.lastResetTrigger = resetTrigger

        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        context.coordinator.cloudNode?.isHidden = !showPointCloud
        context.coordinator.cylinderNode?.isHidden = !showCylinder
        context.coordinator.ringNode?.isHidden = !showSliceRing

        if context.coordinator.lastColorMode != colorMode || context.coordinator.lastStemOnly != stemOnly {
            context.coordinator.lastColorMode = colorMode
            context.coordinator.lastStemOnly = stemOnly
            context.coordinator.cloudNode?.geometry = buildPointCloudGeometry(
                points: scan.measuredPoints,
                offset: context.coordinator.targetCenter,
                colorMode: colorMode,
                stemOnly: stemOnly
            )
        }

        if context.coordinator.lastResetTrigger != resetTrigger, let cam = context.coordinator.cameraNode {
            context.coordinator.lastResetTrigger = resetTrigger
            cam.simdPosition = SIMD3<Float>(0, 0.6, 3.0)
            cam.look(at: SCNVector3(0, 0, 0))
            uiView.pointOfView = cam
        }
    }

    private func buildPointCloudGeometry(
        points: [MeasuredPoint],
        offset: SIMD3<Float>,
        colorMode: PointCloudColorMode,
        stemOnly: Bool
    ) -> SCNGeometry? {
        let filtered = stemOnly ? points.filter { $0.classification == .stem } : points
        guard !filtered.isEmpty else { return nil }

        // Display cap for smooth interactive orbit on iPhone without altering LAS export
        let maxDisplay = 40_000
        let step = max(1, filtered.count / maxDisplay)
        var positions: [SIMD3<Float>] = []
        var colors: [SIMD4<Float>] = []
        positions.reserveCapacity(min(filtered.count, maxDisplay))
        colors.reserveCapacity(min(filtered.count, maxDisplay))

        var i = 0
        while i < filtered.count {
            let p = filtered[i]
            positions.append(p.position - offset)
            colors.append(vertexColor(for: p, mode: colorMode))
            i += step
        }

        let posData = positions.withUnsafeBytes { Data($0) }
        let colData = colors.withUnsafeBytes { Data($0) }
        let vSrc = SCNGeometrySource(
            data: posData, semantic: .vertex, vectorCount: positions.count,
            usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: MemoryLayout<Float>.size,
            dataOffset: 0, dataStride: MemoryLayout<SIMD3<Float>>.stride
        )
        let cSrc = SCNGeometrySource(
            data: colData, semantic: .color, vectorCount: colors.count,
            usesFloatComponents: true, componentsPerVector: 4, bytesPerComponent: MemoryLayout<Float>.size,
            dataOffset: 0, dataStride: MemoryLayout<SIMD4<Float>>.stride
        )
        let indices = (0..<Int32(positions.count)).map { $0 }
        let elem = SCNGeometryElement(
            data: indices.withUnsafeBytes { Data($0) },
            primitiveType: .point, primitiveCount: positions.count, bytesPerIndex: MemoryLayout<Int32>.size
        )
        elem.pointSize = 4.2
        elem.minimumPointScreenSpaceRadius = 2.0
        elem.maximumPointScreenSpaceRadius = 6.5

        let geom = SCNGeometry(sources: [vSrc, cSrc], elements: [elem])
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        geom.materials = [mat]
        return geom
    }

    private func vertexColor(for p: MeasuredPoint, mode: PointCloudColorMode) -> SIMD4<Float> {
        switch mode {
        case .rgb:
            if p.hasColor {
                return SIMD4<Float>(
                    Float(p.red) / 255.0,
                    Float(p.green) / 255.0,
                    Float(p.blue) / 255.0,
                    1.0
                )
            }
            // Fallback when viewing a legacy/synthetic cloud without RGB
            return vertexColor(for: p, mode: .classification)
        case .classification:
            switch p.classification {
            case .stem:
                return SIMD4<Float>(0.16, 0.88, 0.46, 0.98)
            case .ground:
                return SIMD4<Float>(0.72, 0.52, 0.34, 0.85)
            case .lowVegetation:
                return SIMD4<Float>(0.90, 0.68, 0.28, 0.68)
            case .unclassified, .neverClassified:
                return SIMD4<Float>(0.55, 0.60, 0.68, 0.45)
            }
        case .confidence:
            if p.confidence == .high {
                return SIMD4<Float>(0.22, 0.88, 0.48, 0.92)
            } else {
                return SIMD4<Float>(0.98, 0.72, 0.22, 0.78)
            }
        }
    }
}
