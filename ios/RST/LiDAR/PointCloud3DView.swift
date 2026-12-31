import RSTLiDARCore
import SceneKit
import SwiftUI

/// On-demand interactive 3D point-cloud + fitted virtual cylinder + exact 2D slice plane viewer (Issue #8 §3).
/// Consumes the EXACT same measured cloud, fitted stem axis/cylinder, and measurement height as `CrossSection2DView`.
struct PointCloud3DView: View {
    let scan: CompletedLiDARScan
    let sessionCache: ScanSessionCache
    @Environment(\.dismiss) private var dismiss

    @State private var showPointCloud = true
    @State private var showCylinder = true
    @State private var showSliceRing = true
    @State private var resetTrigger = UUID()
    @State private var lasURL: URL?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                SceneKitPointCloudContainer(
                    scan: scan,
                    showPointCloud: showPointCloud,
                    showCylinder: showCylinder,
                    showSliceRing: showSliceRing,
                    resetTrigger: resetTrigger
                )
                .ignoresSafeArea(edges: .horizontal)

                VStack(spacing: 10) {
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
                        Text("\(scan.measuredPoints.count) uppmätta punkter · lokalt metriskt koordinatsystem")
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
                ToolbarItem(placement: .confirmationAction) {
                    Button("Stäng") { dismiss() }
                }
            }
        }
    }
}

private struct SceneKitPointCloudContainer: UIViewRepresentable {
    let scan: CompletedLiDARScan
    let showPointCloud: Bool
    let showCylinder: Bool
    let showSliceRing: Bool
    let resetTrigger: UUID

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var lastResetTrigger = UUID()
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
        let cloudNode = buildPointCloudNode(points: scan.measuredPoints, offset: center)
        scene.rootNode.addChildNode(cloudNode)
        context.coordinator.cloudNode = cloudNode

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

        if context.coordinator.lastResetTrigger != resetTrigger, let cam = context.coordinator.cameraNode {
            context.coordinator.lastResetTrigger = resetTrigger
            cam.simdPosition = SIMD3<Float>(0, 0.6, 3.0)
            cam.look(at: SCNVector3(0, 0, 0))
            uiView.pointOfView = cam
        }
    }

    private func buildPointCloudNode(points: [MeasuredPoint], offset: SIMD3<Float>) -> SCNNode {
        guard !points.isEmpty else { return SCNNode() }
        // Display cap for smooth interactive orbit on iPhone without altering LAS export
        let step = max(1, points.count / 25_000)
        var positions: [SIMD3<Float>] = []
        var colors: [SIMD4<Float>] = []
        positions.reserveCapacity(min(points.count, 25_000))
        colors.reserveCapacity(min(points.count, 25_000))

        var i = 0
        while i < points.count {
            let p = points[i]
            positions.append(p.position - offset)
            if p.confidence == .high {
                colors.append(SIMD4<Float>(0.22, 0.88, 0.48, 0.92))
            } else {
                colors.append(SIMD4<Float>(0.98, 0.72, 0.22, 0.78))
            }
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
        elem.pointSize = 4.0
        elem.minimumPointScreenSpaceRadius = 2.0
        elem.maximumPointScreenSpaceRadius = 6.0

        let geom = SCNGeometry(sources: [vSrc, cSrc], elements: [elem])
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        geom.materials = [mat]
        return SCNNode(geometry: geom)
    }
}
