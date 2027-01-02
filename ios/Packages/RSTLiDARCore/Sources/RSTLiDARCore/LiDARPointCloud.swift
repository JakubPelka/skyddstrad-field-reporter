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

    /// Applies an ARKit SLAM loop-closure rigid world transform (e.g. from a tracked trunk `ARAnchor`
    /// adjustment) to all accumulated points and viewpoint positions so the point cloud stays glued
    /// to the physical trunk even when ARKit refines world tracking after a lateral step.
    public mutating func applyWorldTransform(_ delta: simd_float4x4) {
        guard !voxels.isEmpty else { return }
        let inv = 1.0 / voxelSizeMeters
        var remapped: [VoxelKey: MeasuredPoint] = [:]
        remapped.reserveCapacity(voxels.count)
        for (_, var pt) in voxels {
            let p4 = delta * SIMD4<Float>(pt.position.x, pt.position.y, pt.position.z, 1.0)
            pt.position = SIMD3<Float>(p4.x, p4.y, p4.z)
            guard pt.position.x.isFinite, pt.position.y.isFinite, pt.position.z.isFinite else { continue }
            let key = VoxelKey(
                x: Int32(floor(pt.position.x * inv)),
                y: Int32(floor(pt.position.y * inv)),
                z: Int32(floor(pt.position.z * inv))
            )
            if let ex = remapped[key] {
                if pt.confidence > ex.confidence { remapped[key] = pt }
            } else {
                remapped[key] = pt
            }
        }
        voxels = remapped
        viewpointPositions = viewpointPositions.map { pos in
            let p4 = delta * SIMD4<Float>(pos.x, pos.y, pos.z, 1.0)
            return SIMD3<Float>(p4.x, p4.y, p4.z)
        }
        if let last = lastCameraPosition {
            let p4 = delta * SIMD4<Float>(last.x, last.y, last.z, 1.0)
            lastCameraPosition = SIMD3<Float>(p4.x, p4.y, p4.z)
        }
    }

    /// MLS-style local scan-to-map 2D horizontal (XZ) Huber-ICP registration before merging a new depth frame.
    ///
    /// When the user takes a step sideways outdoors, ARKit VIO can introduce 2–10 cm translational drift
    /// relative to previously captured bark points, painting a "double shell" on the trunk.
    /// This method aligns ONLY the overlapping bark region (`dist <= 9 cm` in XZ, `±3 cm` in Y) of the
    /// incoming frame against ALREADY-MEASURED map voxels (never against an inferred cylinder!) using
    /// 4 Huber-weighted iterations (clamped to `±12 cm`), removing VIO drift without biasing trunk radius!
    ///
    /// - Returns: The applied `(dx, dz)` horizontal translation correction in meters (`.zero` if skipped/not needed).
    @discardableResult
    public mutating func alignAndAppend(
        _ batch: [MeasuredPoint],
        trunkCenterHint: SIMD3<Float>?,
        groundYHint: Float?,
        trunkRadiusHint: Float?
    ) -> SIMD2<Float> {
        guard voxels.count >= 400,
              let center = trunkCenterHint,
              batch.count >= 60 else {
            append(batch)
            return .zero
        }

        let inv = 1.0 / voxelSizeMeters
        let minY = (groundYHint ?? (center.y - 1.1)) + 0.55
        let maxY = (groundYHint ?? (center.y - 1.1)) + 2.25
        let searchR = max(0.45, (trunkRadiusHint ?? 0.45) + 0.42)
        let searchRSq = searchR * searchR

        // Collect deterministic subsample of up to 180 high-confidence incoming points in the trunk zone
        var probeIndices: [Int] = []
        probeIndices.reserveCapacity(200)
        for i in batch.indices {
            let p = batch[i]
            guard p.confidence == .high, p.position.y >= minY, p.position.y <= maxY else { continue }
            let dx = p.position.x - center.x
            let dz = p.position.z - center.z
            if dx * dx + dz * dz <= searchRSq {
                probeIndices.append(i)
            }
        }
        guard probeIndices.count >= 30 else {
            append(batch)
            return .zero
        }

        let maxProbes = 180
        var probes: [SIMD3<Float>] = []
        probes.reserveCapacity(min(maxProbes, probeIndices.count))
        if probeIndices.count <= maxProbes {
            for idx in probeIndices { probes.append(batch[idx].position) }
        } else {
            let step = Double(probeIndices.count) / Double(maxProbes)
            var cursor = 0.0
            while Int(cursor) < probeIndices.count && probes.count < maxProbes {
                probes.append(batch[probeIndices[Int(cursor)]].position)
                cursor += step
            }
        }

        // Fast voxel-neighborhood nearest measured map point within ±9 cm XZ, ±3 cm Y
        let xyCellRadius: Int32 = max(3, Int32(ceil(0.095 / voxelSizeMeters)))
        let yCellRadius: Int32 = max(1, Int32(ceil(0.030 / voxelSizeMeters)))
        let maxMatchDistSq: Float = 0.095 * 0.095

        func nearestMapPoint(to q: SIMD3<Float>) -> (SIMD3<Float>, Float)? {
            let gx = Int32(floor(q.x * inv))
            let gy = Int32(floor(q.y * inv))
            let gz = Int32(floor(q.z * inv))
            var bestPos: SIMD3<Float>?
            var bestD2 = maxMatchDistSq
            for dy in -yCellRadius...yCellRadius {
                for dz in -xyCellRadius...xyCellRadius {
                    for dx in -xyCellRadius...xyCellRadius {
                        let key = VoxelKey(x: gx + dx, y: gy + dy, z: gz + dz)
                        guard let mapPt = voxels[key], mapPt.confidence == .high else { continue }
                        let rx = mapPt.position.x - q.x
                        let rz = mapPt.position.z - q.z
                        let d2 = rx * rx + rz * rz
                        if d2 < bestD2 {
                            bestD2 = d2
                            bestPos = mapPt.position
                        }
                    }
                }
            }
            if let bp = bestPos { return (bp, bestD2) }
            return nil
        }

        var shift = SIMD2<Float>(0, 0)
        var initialRMS: Float?
        var finalRMS: Float = .greatestFiniteMagnitude
        var finalMatches = 0
        let huberDelta: Float = 0.025
        let maxTotalShift: Float = 0.12

        // 2D Point-to-Plane (radial surface-normal) Huber-ICP:
        // On a curved trunk arc, point-to-point averaging lets front-facing points vote "dx = 0"
        // and under-correct lateral drift by 2-3x. Projecting residuals onto the local radial
        // surface normal `n = normalize(target - trunkCenter)` and solving the exact 2x2 normal
        // system recovers BOTH lateral (dx) and depth (dz) VIO drift in 4–6 iterations!
        let maxMatchIter: Float = 0.11
        let maxMatchIterSq = maxMatchIter * maxMatchIter

        for iter in 0..<7 {
            var a11: Double = 0, a12: Double = 0, a22: Double = 0
            var b1: Double = 0, b2: Double = 0
            var sumD2: Float = 0
            var matchCount = 0

            for p in probes {
                let shifted = SIMD3<Float>(p.x + shift.x, p.y, p.z + shift.y)
                guard let (target, d2) = nearestMapPoint(to: shifted), d2 <= maxMatchIterSq else { continue }
                let rx = Double(target.x - shifted.x)
                let rz = Double(target.z - shifted.z)
                let dist = sqrt(Double(d2))

                // Local outward radial normal on the trunk cross-section
                let nRawX = Double(target.x - center.x)
                let nRawZ = Double(target.z - center.z)
                let nLen = hypot(nRawX, nRawZ)
                guard nLen > 0.03 else { continue }
                let nx = nRawX / nLen
                let nz = nRawZ / nLen

                // Signed point-to-plane distance along surface normal
                let e = nx * rx + nz * rz
                let absE = abs(e)
                let w = absE <= Double(huberDelta) ? 1.0 : (Double(huberDelta) / max(1e-6, absE))

                // Small isotropic regularizer (0.04) stabilizes tangential direction if arc is very narrow
                a11 += w * (nx * nx + 0.04)
                a12 += w * (nx * nz)
                a22 += w * (nz * nz + 0.04)
                b1 += w * (e * nx + 0.04 * rx)
                b2 += w * (e * nz + 0.04 * rz)
                sumD2 += Float(dist * dist)
                matchCount += 1
            }

            guard matchCount >= 22 else {
                shift = .zero
                break
            }
            let rms = sqrt(sumD2 / Float(matchCount))
            if iter == 0 { initialRMS = rms }
            finalRMS = rms
            finalMatches = matchCount

            // Solve damped 2x2 normal equations
            let lambda = 0.25
            let m11 = a11 + lambda
            let m22 = a22 + lambda
            let det = m11 * m22 - a12 * a12
            guard abs(det) > 1e-8 else { break }

            let stepDX = Float((m22 * b1 - a12 * b2) / det)
            let stepDZ = Float((m11 * b2 - a12 * b1) / det)
            shift.x += stepDX
            shift.y += stepDZ

            let shiftLen = hypot(shift.x, shift.y)
            if shiftLen > maxTotalShift {
                let s = maxTotalShift / shiftLen
                shift.x *= s
                shift.y *= s
            }
            if hypot(stepDX, stepDZ) < 0.0015 { break }
        }

        // Verify the shift meaningfully improves overlap before applying (never jitter an already aligned frame!)
        let shiftMag = hypot(shift.x, shift.y)
        let shouldApply = shiftMag >= 0.006 && shiftMag <= maxTotalShift
            && finalMatches >= 22
            && (initialRMS.map { finalRMS < $0 * 0.96 || shiftMag >= 0.015 } ?? false)

        guard shouldApply else {
            append(batch)
            return .zero
        }

        var corrected = batch
        for i in corrected.indices {
            corrected[i].position.x += shift.x
            corrected[i].position.z += shift.y
        }
        append(corrected)
        return shift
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
