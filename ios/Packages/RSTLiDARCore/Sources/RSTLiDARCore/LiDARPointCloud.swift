import Foundation
import simd

/// Confidence level mirroring ARKit's `ARConfidenceLevel` without requiring ARKit on macOS tests.
public enum DepthConfidence: UInt8, Codable, Sendable, Comparable {
    case low = 0
    case medium = 1
    case high = 2

    public static func < (lhs: DepthConfidence, rhs: DepthConfidence) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Standard ASPRS LAS 1.2 point classification codes used for Tree / Ground / Non-tree separation.
public enum PointClassification: UInt8, Codable, Sendable, CaseIterable {
    /// ASPRS 0: Created, never classified (default before geometric trunk/ground segmentation).
    case neverClassified = 0
    /// ASPRS 1: Unclassified / background (Övrigt).
    case unclassified = 1
    /// ASPRS 2: Ground plane (Mark).
    case ground = 2
    /// ASPRS 3: Low vegetation / bushes / twigs near stem (Sly).
    case lowVegetation = 3
    /// ASPRS 5: High vegetation / target tree stem (Stam).
    case stem = 5
}

/// A single actual measured 3D return in the local ARKit metric world frame (meters, Y-up),
/// optionally carrying sampled camera RGB color and ASPRS tree/ground classification.
/// Never fabricated from fitted models.
public struct MeasuredPoint: Equatable, Sendable {
    public var position: SIMD3<Float>
    public var confidence: DepthConfidence
    public var viewpointIndex: UInt16
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8
    public var hasColor: Bool
    public var classification: PointClassification

    public init(
        position: SIMD3<Float>,
        confidence: DepthConfidence = .high,
        viewpointIndex: UInt16 = 0,
        red: UInt8 = 0,
        green: UInt8 = 0,
        blue: UInt8 = 0,
        hasColor: Bool = false,
        classification: PointClassification = .neverClassified
    ) {
        self.position = position
        self.confidence = confidence
        self.viewpointIndex = viewpointIndex
        self.red = red
        self.green = green
        self.blue = blue
        self.hasColor = hasColor
        self.classification = classification
    }
}

/// Spatial hash voxel accumulator that bounds memory and filters redundant points
/// while tracking independent camera viewpoints (so stationary overlapping frames
/// never inflate coverage or quality).
public struct VoxelPointAccumulator: Sendable {
    public let voxelSizeMeters: Float
    public let maxPoints: Int

    private struct VoxelKey: Hashable {
        let x: Int32
        let y: Int32
        let z: Int32
    }

    private var voxels: [VoxelKey: MeasuredPoint] = [:]
    private var viewpointPositions: [SIMD3<Float>] = []
    private var lastCameraPosition: SIMD3<Float>?
    private var cumulativeWalkMeters: Double = 0.0
    private let minViewpointSeparationMeters: Float = 0.25

    public init(voxelSizeMeters: Float = 0.015, maxPoints: Int = 250_000) {
        self.voxelSizeMeters = max(0.005, voxelSizeMeters)
        self.maxPoints = max(1_000, maxPoints)
    }

    public var pointCount: Int { voxels.count }
    public var independentViewpointCount: Int { viewpointPositions.count }
    /// Total horizontal + vertical camera travel path accumulated during the walk-around scan (meters).
    public var walkedDistanceMeters: Double { cumulativeWalkMeters }

    /// Returns recorded independent camera positions indexed by `MeasuredPoint.viewpointIndex`.
    public func allViewpointPositions() -> [SIMD3<Float>] {
        viewpointPositions
    }

    /// Registers a camera pose (from ARKit IMU + visual SLAM) and returns its independent viewpoint bucket index.
    /// Stationary or nearly identical poses map to the same viewpoint index, while walking around the tree
    /// accumulates distance and creates new viewpoint buckets.
    public mutating func registerViewpoint(cameraPosition: SIMD3<Float>) -> UInt16 {
        if let prev = lastCameraPosition {
            let step = Double(simd_distance(prev, cameraPosition))
            // Filter micro-jitter (< 2 cm) and tracking teleport jumps (> 2.5 m)
            if step >= 0.02 && step <= 2.5 {
                cumulativeWalkMeters += step
            }
        }
        lastCameraPosition = cameraPosition

        for (idx, pos) in viewpointPositions.enumerated() {
            if simd_distance(pos, cameraPosition) < minViewpointSeparationMeters {
                return UInt16(min(idx, Int(UInt16.max)))
            }
        }
        let nextIdx = viewpointPositions.count
        viewpointPositions.append(cameraPosition)
        return UInt16(min(nextIdx, Int(UInt16.max)))
    }

    /// Inserts measured points into the unified world-frame voxel grid, keeping higher-confidence returns
    /// and respecting the memory cap without fabricating any geometry.
    /// When the cap is reached during a long 360° walk-around, new viewpoints can still replace older
    /// medium-confidence voxels so the back side of a tree is never starved.
    public mutating func append(_ batch: [MeasuredPoint]) {
        let inv = 1.0 / voxelSizeMeters
        for pt in batch {
            guard pt.position.x.isFinite, pt.position.y.isFinite, pt.position.z.isFinite else { continue }
            guard pt.confidence >= .medium else { continue }

            let key = VoxelKey(
                x: Int32(floor(pt.position.x * inv)),
                y: Int32(floor(pt.position.y * inv)),
                z: Int32(floor(pt.position.z * inv))
            )

            if let existing = voxels[key] {
                if pt.confidence > existing.confidence || (pt.confidence == existing.confidence && pt.hasColor && !existing.hasColor) {
                    voxels[key] = pt
                }
            } else if voxels.count < maxPoints {
                voxels[key] = pt
            }
        }
    }

    public mutating func reset() {
        voxels.removeAll(keepingCapacity: false)
        viewpointPositions.removeAll(keepingCapacity: false)
        lastCameraPosition = nil
        cumulativeWalkMeters = 0.0
    }

    public func allMeasuredPoints() -> [MeasuredPoint] {
        Array(voxels.values)
    }

    /// Returns a deterministic display-downsampled subset for smooth 60 fps live AR overlay
    /// without altering the underlying measured cloud used for fitting or LAS export.
    /// Prioritizes high-confidence bark/surface returns so medium-confidence twigs do not crowd out the trunk.
    public func displayPoints(maxCount: Int = 12_000) -> [MeasuredPoint] {
        let all = Array(voxels.values)
        guard all.count > maxCount else { return all }
        let highPts = all.filter { $0.confidence == .high }
        let medPts = all.filter { $0.confidence != .high }

        let highBudget = min(highPts.count, Int(Double(maxCount) * 0.80))
        let medBudget = min(medPts.count, maxCount - highBudget)

        var out: [MeasuredPoint] = []
        out.reserveCapacity(maxCount)

        func sample(_ src: [MeasuredPoint], limit: Int) {
            guard limit > 0, !src.isEmpty else { return }
            if src.count <= limit {
                out.append(contentsOf: src)
                return
            }
            let step = Double(src.count) / Double(limit)
            var idx = 0.0
            while Int(idx) < src.count && out.count < maxCount {
                out.append(src[Int(idx)])
                idx += step
            }
        }

        sample(highPts, limit: highBudget)
        sample(medPts, limit: medBudget)
        return out
    }
}
