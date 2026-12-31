import Foundation
import simd

// MARK: - Height Protocol, Quality, Guidance & Shared 2D/3D Fit Result

public enum MeasurementHeightMode: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Naturvårdsverket veteran-tree protocol: narrowest suitable single-stem section up to 1.3 m.
    case narrowestUpTo130cm = "Smalast ≤ 1,3 m"
    /// Standard forestry DBH at 1.3 m above ground base.
    case dbh130cm = "DBH 1,3 m"

    public var id: String { rawValue }
}

public enum FitQuality: String, Codable, Sendable, Comparable {
    case insufficient = "Otillräcklig"
    case provisional = "Preliminär"
    case good = "Bra"
    case high = "Hög"

    private var rank: Int {
        switch self {
        case .insufficient: return 0
        case .provisional: return 1
        case .good: return 2
        case .high: return 3
        }
    }

    public static func < (lhs: FitQuality, rhs: FitQuality) -> Bool {
        lhs.rank < rhs.rank
    }

    public var isCommittable: Bool { self >= .provisional }
}

public enum ScanGuidance: Equatable, Sendable {
    case aimAtTrunkAndGround
    case includeGroundBase
    case moveCloserOrAimAtTrunk
    case ambiguousTarget
    case keepSweepingForCoverage
    case moveAroundAnotherSide
    case readyProvisional
    case readyGood
    case readyHigh

    public var swedishMessage: String {
        switch self {
        case .aimAtTrunkAndGround:
            return "Sikta mot stambasen och marken, svep långsamt upp mot 1,3 m."
        case .includeGroundBase:
            return "Fånga marken vid stambasen för att bestämma mäthöjd."
        case .moveCloserOrAimAtTrunk:
            return "Otillräcklig stamgeometri – rikta mot stammen och rör dig långsamt."
        case .ambiguousTarget:
            return "Flera stammar eller sly i vägen – sikta tydligare på målstammen."
        case .keepSweepingForCoverage:
            return "Otillräcklig täckning – gå långsamt runt en bit av stammen."
        case .moveAroundAnotherSide:
            return "Preliminärt mått klart – visa en sida till för högre säkerhet."
        case .readyProvisional:
            return "Preliminär uppskattning klar. Skanna gärna lite längre eller tryck Slutför."
        case .readyGood:
            return "Bra täckning. Du kan slutföra eller gå vidare runt stammen."
        case .readyHigh:
            return "Hög täckning och stabil passning. Klar att slutföra."
        }
    }
}

/// Angular interval `[startAngle, endAngle]` in radians `[-π, π]` or `[0, 2π]` used by 2D slice rendering
/// to visually separate LiDAR-measured arcs from mathematically inferred (unseen) arcs.
public struct ArcInterval: Equatable, Sendable {
    public let startRadians: Double
    public let endRadians: Double

    public init(startRadians: Double, endRadians: Double) {
        self.startRadians = startRadians
        self.endRadians = endRadians
    }
}

/// Orthographic 2D transverse cross-section at the exact fitted measurement height,
/// viewed down `stemAxis`. Shared directly by BOTH 2D slice view and 3D cylinder/plane viewer!
public struct CrossSectionSlice: Equatable, Sendable {
    public let measurementHeightMeters: Double
    public let sliceThicknessMeters: Double
    public let sliceOriginWorld: SIMD3<Float>
    public let uAxisWorld: SIMD3<Float>
    public let vAxisWorld: SIMD3<Float>
    public let stemAxisWorld: SIMD3<Float>

    public let center2D: SIMD2<Double>
    public let radiusMeters: Double
    public let inlierPoints2D: [SIMD2<Double>]
    public let outlierPoints2D: [SIMD2<Double>]
    public let measuredArcs: [ArcInterval]
    public let inferredArcs: [ArcInterval]

    public let angularCoverageDegrees: Double
    public let residualRMSMeters: Double
    public let observedArcPerimeterMeters: Double
    public let isIrregularCrossSection: Bool
    public let independentViewpointsInSlice: Int
}

/// Complete on-device trunk measurement result linking 3D cylinder geometry, 2D slice,
/// numeric circumference/diameter, uncertainty, irregularity qualification, and SST threshold caution.
public struct TrunkFitResult: Equatable, Sendable {
    public let quality: FitQuality
    public let guidance: ScanGuidance
    public let heightMode: MeasurementHeightMode

    /// Fitted circular-model diameter & circumference in centimetres.
    public let diameterCm: Double?
    public let circumferenceCm: Double?
    /// Conservative ± uncertainty estimate in centimetres based on residual & arc coverage.
    public let uncertaintyCm: Double?

    /// Actual observed polyline arc length in the slice (distinct from π × diameter!).
    public let observedArcLengthCm: Double?
    /// Explicit qualification when cross-section deviates from circularity (fluted/hollow/splayed).
    public let isIrregularCrossSection: Bool
    public let irregularityNote: String?

    /// Ground reference & 3D stem cylinder geometry (for live AR cylinder + 3D viewer).
    public let groundPointWorld: SIMD3<Float>?
    public let groundNormalWorld: SIMD3<Float>?
    public let stemBaseWorld: SIMD3<Float>?
    public let stemAxisWorld: SIMD3<Float>?
    public let stemTiltDegrees: Double?
    public let fittedCylinderHeightMeters: Double?
    public let actualMeasurementHeightMeters: Double?

    /// Shared 2D/3D cross-section slice at `actualMeasurementHeightMeters`.
    public let slice: CrossSectionSlice?

    /// Non-nil when the estimate sits close to SST thresholds (126 cm hollow / 314 cm giant)
    /// and therefore requires manual tape verification before classification.
    public let sstThresholdWarning: String?

    /// Diagnostics
    public let totalPointCount: Int
    public let angularCoverageDegrees: Double
    public let residualRMSCm: Double?
    public let independentViewpoints: Int

    public var isValid: Bool {
        quality.isCommittable && circumferenceCm != nil && slice != nil
    }

    public var roundedCircumferenceCm: Int? {
        circumferenceCm.map { Int($0.rounded()) }
    }

    public static func empty(
        guidance: ScanGuidance,
        heightMode: MeasurementHeightMode,
        totalPoints: Int,
        viewpoints: Int
    ) -> TrunkFitResult {
        TrunkFitResult(
            quality: .insufficient,
            guidance: guidance,
            heightMode: heightMode,
            diameterCm: nil,
            circumferenceCm: nil,
            uncertaintyCm: nil,
            observedArcLengthCm: nil,
            isIrregularCrossSection: false,
            irregularityNote: nil,
            groundPointWorld: nil,
            groundNormalWorld: nil,
            stemBaseWorld: nil,
            stemAxisWorld: nil,
            stemTiltDegrees: nil,
            fittedCylinderHeightMeters: nil,
            actualMeasurementHeightMeters: nil,
            slice: nil,
            sstThresholdWarning: nil,
            totalPointCount: totalPoints,
            angularCoverageDegrees: 0,
            residualRMSCm: nil,
            independentViewpoints: viewpoints
        )
    }
}

// MARK: - Deterministic On-Device Trunk Segmentation & Robust Fitting Engine

public enum TrunkFittingEngine {
    public struct Config: Sendable {
        public var minRadiusMeters: Double = 0.08     // ~50 cm circumference
        public var maxRadiusMeters: Double = 2.20     // ~1380 cm giant veteran oak
        public var sliceHalfThicknessMeters: Double = 0.05 // 10 cm slice thickness
        public var targetCorridorRadiusMeters: Double = 2.2
        public var minArcDegreesForProvisional: Double = 55.0
        public var minInliersForFit: Int = 20

        public init() {}
    }

    /// Fits a ground-referenced, reticle-targeted dominant cylindrical stem and extracts the
    /// perpendicular cross-section at DBH (1.3 m) or narrowest single-stem section ≤ 1.3 m.
    ///
    /// Completely deterministic (fixed-seed RANSAC) so Stage A unit tests are 100% reproducible.
    public static func fit(
        points: [MeasuredPoint],
        targetRayOrigin: SIMD3<Float>,
        targetRayDirection: SIMD3<Float>,
        targetFocusPoint: SIMD3<Float>? = nil,
        heightMode: MeasurementHeightMode = .narrowestUpTo130cm,
        config: Config = Config()
    ) -> TrunkFitResult {
        let totalViewpoints = Set(points.map(\.viewpointIndex)).count
        guard points.count >= 60 else {
            return .empty(guidance: .aimAtTrunkAndGround, heightMode: heightMode, totalPoints: points.count, viewpoints: totalViewpoints)
        }

        let rayDir = simd_length(targetRayDirection) > 1e-5
            ? simd_normalize(targetRayDirection)
            : SIMD3<Float>(0, 0, -1)

        // 1. Determine aim focus anchor (explicit hit point, or median of coherent points near the reticle ray)
        guard let anchor = resolveAimAnchor(
            points: points,
            rayOrigin: targetRayOrigin,
            rayDir: rayDir,
            explicitFocus: targetFocusPoint
        ) else {
            return .empty(guidance: .moveCloserOrAimAtTrunk, heightMode: heightMode, totalPoints: points.count, viewpoints: totalViewpoints)
        }

        // 2. Estimate local ground reference around the aimed trunk base
        guard let ground = estimateGroundPlane(points: points, around: anchor) else {
            return .empty(guidance: .includeGroundBase, heightMode: heightMode, totalPoints: points.count, viewpoints: totalViewpoints)
        }

        // 3. Multi-band connected stem candidate selection (rejects low shrubs, isolated branches & competing neighbouring stems)
        let localCandidates = points.filter { pt in
            let dXZ = hypot(Double(pt.position.x - anchor.x), Double(pt.position.z - anchor.z))
            guard dXZ <= config.targetCorridorRadiusMeters else { return false }
            let h = heightAbovePlane(pt.position, planePoint: ground.point, planeNormal: ground.normal)
            return h >= 0.25 && h <= 2.25
        }

        guard localCandidates.count >= 40 else {
            return .empty(guidance: .moveCloserOrAimAtTrunk, heightMode: heightMode, totalPoints: points.count, viewpoints: totalViewpoints)
        }

        guard let stemSelection = selectDominantTargetStem(
            candidates: localCandidates,
            groundPoint: ground.point,
            groundNormal: ground.normal,
            rayOrigin: targetRayOrigin,
            rayDir: rayDir,
            anchor: anchor
        ) else {
            return .empty(guidance: .ambiguousTarget, heightMode: heightMode, totalPoints: points.count, viewpoints: totalViewpoints)
        }

        let stemAxis = stemSelection.axis
        let stemBase = stemSelection.baseOnGround
        let stemPoints = stemSelection.points
        let tiltRad = acos(min(1.0, max(-1.0, Double(simd_dot(stemAxis, SIMD3<Float>(0, 1, 0))))))
        let tiltDeg = tiltRad * 180.0 / .pi

        // Orthonormal transverse slice axes (uAxis, vAxis) perpendicular to fitted stemAxis
        let (uAxis, vAxis) = buildPerpendicularBasis(to: stemAxis)

        // 4. Evaluate candidate measurement height(s) perpendicular to stemAxis
        let candidateHeights: [Double]
        switch heightMode {
        case .dbh130cm:
            candidateHeights = [1.30]
        case .narrowestUpTo130cm:
            // Veteran-tree reporting: evaluate single-stem sections from 0.50 m up to 1.30 m
            candidateHeights = [0.50, 0.60, 0.70, 0.80, 0.90, 1.00, 1.10, 1.20, 1.30]
        }

        struct HeightFit {
            let height: Double
            let slice: CrossSectionSlice
            let quality: FitQuality
        }

        var validFits: [HeightFit] = []
        var bestInsufficientSlice: CrossSectionSlice?

        for h in candidateHeights {
            let sliceCenterWorld = stemBase + stemAxis * Float(h)
            if let slice = fitCrossSectionAt(
                height: h,
                sliceOriginWorld: sliceCenterWorld,
                uAxis: uAxis,
                vAxis: vAxis,
                stemAxis: stemAxis,
                points: stemPoints,
                config: config
            ) {
                let q = classifyQuality(slice: slice, config: config)
                if q.isCommittable {
                    validFits.append(HeightFit(height: h, slice: slice, quality: q))
                } else if bestInsufficientSlice == nil || slice.angularCoverageDegrees > (bestInsufficientSlice?.angularCoverageDegrees ?? 0) {
                    bestInsufficientSlice = slice
                }
            }
        }

        guard !validFits.isEmpty else {
            let cov = bestInsufficientSlice?.angularCoverageDegrees ?? 0
            return TrunkFitResult(
                quality: .insufficient,
                guidance: cov > 15 ? .keepSweepingForCoverage : .moveCloserOrAimAtTrunk,
                heightMode: heightMode,
                diameterCm: nil,
                circumferenceCm: nil,
                uncertaintyCm: nil,
                observedArcLengthCm: nil,
                isIrregularCrossSection: false,
                irregularityNote: nil,
                groundPointWorld: ground.point,
                groundNormalWorld: ground.normal,
                stemBaseWorld: stemBase,
                stemAxisWorld: stemAxis,
                stemTiltDegrees: tiltDeg,
                fittedCylinderHeightMeters: nil,
                actualMeasurementHeightMeters: nil,
                slice: bestInsufficientSlice,
                sstThresholdWarning: nil,
                totalPointCount: points.count,
                angularCoverageDegrees: cov,
                residualRMSCm: bestInsufficientSlice.map { $0.residualRMSMeters * 100.0 },
                independentViewpoints: totalViewpoints
            )
        }

        // Choose final slice:
        // - For DBH: the 1.30 m slice.
        // - For narrowest <= 1.3 m: pick the narrowest valid single-stem section (preferring non-irregular fits when available).
        let chosen: HeightFit
        if heightMode == .narrowestUpTo130cm {
            let regularFits = validFits.filter { !$0.slice.isIrregularCrossSection }
            let pool = regularFits.isEmpty ? validFits : regularFits
            chosen = pool.min { $0.slice.radiusMeters < $1.slice.radiusMeters }!
        } else {
            chosen = validFits[0]
        }

        let slice = chosen.slice
        let quality = chosen.quality
        let diameterCm = slice.radiusMeters * 2.0 * 100.0
        let circumferenceCm = 2.0 * .pi * slice.radiusMeters * 100.0
        let rmsCm = slice.residualRMSMeters * 100.0
        let observedArcCm = slice.observedArcPerimeterMeters * 100.0

        // Conservative uncertainty model: scales with radial RMS residual and inversely with angular coverage
        let coverageFactor = max(1.0, 180.0 / max(55.0, slice.angularCoverageDegrees))
        let uncertaintyCm = max(2.0, (rmsCm * 2.0 * .pi * 0.65 * coverageFactor).rounded())

        let irregularNote: String? = slice.isIrregularCrossSection
            ? "Oregelbunden/ihålig tvärsnittsform (avvikelse \(String(format: "%.1f", rmsCm)) cm) – modellomkrets (π×Ø) kan skilja sig från verklig bandmåttsomkrets. Kontrollera med måttband."
            : nil

        // Conservative SST threshold check (126 cm grovt hålträd, 314 cm jätteträd)
        let thresholdMargin = max(15.0, uncertaintyCm * 1.5)
        let sstWarning: String?
        if abs(circumferenceCm - 314.16) <= thresholdMargin {
            sstWarning = "Nära SST-gränsen för jätteträd (314 cm, osäkerhet ±\(Int(uncertaintyCm)) cm) – verifiera med måttband!"
        } else if abs(circumferenceCm - 125.66) <= thresholdMargin {
            sstWarning = "Nära SST-gränsen för grovt hålträd (126 cm, osäkerhet ±\(Int(uncertaintyCm)) cm) – verifiera med måttband!"
        } else {
            sstWarning = nil
        }

        let guidance: ScanGuidance
        switch quality {
        case .high: guidance = .readyHigh
        case .good: guidance = .readyGood
        case .provisional: guidance = slice.angularCoverageDegrees < 100 ? .moveAroundAnotherSide : .readyProvisional
        case .insufficient: guidance = .keepSweepingForCoverage
        }

        // Refine stem center in 3D at the chosen slice height so the live cylinder is dead-on centered!
        let refinedSliceCenterWorld = slice.sliceOriginWorld
            + slice.uAxisWorld * Float(slice.center2D.x)
            + slice.vAxisWorld * Float(slice.center2D.y)
        let refinedBaseWorld = refinedSliceCenterWorld - stemAxis * Float(chosen.height)

        return TrunkFitResult(
            quality: quality,
            guidance: guidance,
            heightMode: heightMode,
            diameterCm: diameterCm,
            circumferenceCm: circumferenceCm,
            uncertaintyCm: uncertaintyCm,
            observedArcLengthCm: observedArcCm,
            isIrregularCrossSection: slice.isIrregularCrossSection,
            irregularityNote: irregularNote,
            groundPointWorld: ground.point,
            groundNormalWorld: ground.normal,
            stemBaseWorld: refinedBaseWorld,
            stemAxisWorld: stemAxis,
            stemTiltDegrees: tiltDeg,
            fittedCylinderHeightMeters: max(1.6, chosen.height + 0.5),
            actualMeasurementHeightMeters: chosen.height,
            slice: slice,
            sstThresholdWarning: sstWarning,
            totalPointCount: points.count,
            angularCoverageDegrees: slice.angularCoverageDegrees,
            residualRMSCm: rmsCm,
            independentViewpoints: max(totalViewpoints, slice.independentViewpointsInSlice)
        )
    }

    // MARK: - Aim Anchor

    private static func resolveAimAnchor(
        points: [MeasuredPoint],
        rayOrigin: SIMD3<Float>,
        rayDir: SIMD3<Float>,
        explicitFocus: SIMD3<Float>?
    ) -> SIMD3<Float>? {
        if let focus = explicitFocus {
            return focus
        }
        // Find points within a 0.55 m cone/tube around the reticle ray between 0.5 m and 5.5 m away
        var scored: [(pt: SIMD3<Float>, rayDist: Float, depth: Float)] = []
        for p in points {
            let v = p.position - rayOrigin
            let depth = simd_dot(v, rayDir)
            guard depth >= 0.4 && depth <= 5.5 else { continue }
            let proj = rayOrigin + rayDir * depth
            let perp = simd_distance(p.position, proj)
            if perp <= 0.55 {
                scored.append((p.position, perp, depth))
            }
        }
        guard scored.count >= 15 else { return nil }
        // Use median depth among tightly aimed points (resists foreground twig outliers!)
        let tight = scored.filter { $0.rayDist <= 0.30 }
        let sample = tight.count >= 10 ? tight : scored
        let sortedByDepth = sample.sorted { $0.depth < $1.depth }
        let median = sortedByDepth[sortedByDepth.count / 2]
        return median.pt
    }

    // MARK: - Ground Plane Estimation

    private struct GroundPlane {
        let point: SIMD3<Float>
        let normal: SIMD3<Float>
    }

    private static func estimateGroundPlane(points: [MeasuredPoint], around anchor: SIMD3<Float>) -> GroundPlane? {
        // Points within 2.5 m horizontal radius of the aimed trunk
        let nearby = points.filter {
            hypot(Double($0.position.x - anchor.x), Double($0.position.z - anchor.z)) <= 2.5
        }
        guard nearby.count >= 30 else { return nil }

        let ys = nearby.map { $0.position.y }.sorted()
        let p5 = ys[Int(Double(ys.count) * 0.05)]
        let p95 = ys[Int(Double(ys.count) * 0.95)]
        // Must span at least 0.75 m vertically so we don't mistake a flat wall or bare trunk without ground
        guard (p95 - p5) >= 0.75 else { return nil }

        // Select bottom band near p5 (within +0.30 m of lowest 5th percentile)
        let groundCandidates = nearby.filter { $0.position.y <= p5 + 0.30 }
        guard groundCandidates.count >= 18 else { return nil }

        // Deterministic RANSAC plane fit requiring near-vertical normal (slope <= 35°)
        var rng = SplitMix64(seed: 0x525354_47524E44)
        var bestNormal = SIMD3<Float>(0, 1, 0)
        var bestPoint = SIMD3<Float>(anchor.x, p5, anchor.z)
        var bestInliers = 0
        let n = groundCandidates.count
        let maxSlopeCos: Float = cos(35.0 * .pi / 180.0)

        for _ in 0..<45 {
            let i0 = Int(rng.next() % UInt64(n))
            let i1 = Int(rng.next() % UInt64(n))
            let i2 = Int(rng.next() % UInt64(n))
            guard i0 != i1, i1 != i2, i0 != i2 else { continue }
            let a = groundCandidates[i0].position
            let b = groundCandidates[i1].position
            let c = groundCandidates[i2].position
            let cross = simd_cross(b - a, c - a)
            let len = simd_length(cross)
            guard len > 1e-4 else { continue }
            var normal = cross / len
            if normal.y < 0 { normal = -normal }
            guard normal.y >= maxSlopeCos else { continue }

            var count = 0
            for g in groundCandidates {
                let dist = abs(simd_dot(g.position - a, normal))
                if dist <= 0.06 { count += 1 }
            }
            if count > bestInliers {
                bestInliers = count
                bestNormal = normal
                bestPoint = a
            }
        }

        guard bestInliers >= 12 else { return nil }
        // Verify ground extends horizontally at least 0.45 m (not just a single trunk foot point)
        let inliers = groundCandidates.filter { abs(simd_dot($0.position - bestPoint, bestNormal)) <= 0.06 }
        let minX = inliers.map(\.position.x).min() ?? 0
        let maxX = inliers.map(\.position.x).max() ?? 0
        let minZ = inliers.map(\.position.z).min() ?? 0
        let maxZ = inliers.map(\.position.z).max() ?? 0
        let spread = hypot(Double(maxX - minX), Double(maxZ - minZ))
        guard spread >= 0.40 else { return nil }

        // Project anchor vertically onto ground plane
        let t = simd_dot(bestPoint - anchor, bestNormal) / max(0.2, bestNormal.y)
        let groundUnderAnchor = SIMD3<Float>(anchor.x, anchor.y + t, anchor.z)
        return GroundPlane(point: groundUnderAnchor, normal: bestNormal)
    }

    private static func heightAbovePlane(_ p: SIMD3<Float>, planePoint: SIMD3<Float>, planeNormal: SIMD3<Float>) -> Double {
        Double(simd_dot(p - planePoint, planeNormal))
    }

    // MARK: - Multi-Band Target Stem Selection (Clutter & Neighbouring Stem Rejection)

    private struct SelectedStem {
        let baseOnGround: SIMD3<Float>
        let axis: SIMD3<Float>
        let points: [MeasuredPoint]
    }

    private static func selectDominantTargetStem(
        candidates: [MeasuredPoint],
        groundPoint: SIMD3<Float>,
        groundNormal: SIMD3<Float>,
        rayOrigin: SIMD3<Float>,
        rayDir: SIMD3<Float>,
        anchor: SIMD3<Float>
    ) -> SelectedStem? {
        // Partition into 0.25 m height bands from 0.25 m to 2.00 m (7 bands)
        let bandHeights: [(Double, Double)] = [
            (0.25, 0.50), (0.50, 0.75), (0.75, 1.00),
            (1.00, 1.25), (1.25, 1.50), (1.50, 1.75), (1.75, 2.00)
        ]

        struct BandCluster {
            let bandIdx: Int
            let centroid: SIMD3<Float>
            let points: [MeasuredPoint]
            let horizontalRadius: Float
        }

        // Cluster each band in XZ using spatial grid connected components (cell = 0.14 m)
        var clustersPerBand: [[BandCluster]] = []
        let cellSize: Float = 0.14

        for (bIdx, (hMin, hMax)) in bandHeights.enumerated() {
            let bandPts = candidates.filter {
                let h = heightAbovePlane($0.position, planePoint: groundPoint, planeNormal: groundNormal)
                return h >= hMin && h < hMax
            }
            guard bandPts.count >= 8 else {
                clustersPerBand.append([])
                continue
            }

            struct Cell: Hashable { let cx: Int32; let cz: Int32 }
            var grid: [Cell: [MeasuredPoint]] = [:]
            for p in bandPts {
                let c = Cell(cx: Int32(floor(p.position.x / cellSize)), cz: Int32(floor(p.position.z / cellSize)))
                grid[c, default: []].append(p)
            }

            var visited = Set<Cell>()
            var bandClusters: [BandCluster] = []
            for startCell in grid.keys where !visited.contains(startCell) {
                var queue = [startCell]
                visited.insert(startCell)
                var compPts: [MeasuredPoint] = []
                while let cur = queue.popLast() {
                    if let pts = grid[cur] { compPts.append(contentsOf: pts) }
                    for dx: Int32 in -1...1 {
                        for dz: Int32 in -1...1 where !(dx == 0 && dz == 0) {
                            let nb = Cell(cx: cur.cx + dx, cz: cur.cz + dz)
                            if grid[nb] != nil && !visited.contains(nb) {
                                visited.insert(nb)
                                queue.append(nb)
                            }
                        }
                    }
                }
                guard compPts.count >= 8 else { continue }
                var sum = SIMD3<Float>(0, 0, 0)
                for p in compPts { sum += p.position }
                let centroid = sum / Float(compPts.count)
                let maxR = compPts.map { hypot($0.position.x - centroid.x, $0.position.z - centroid.z) }.max() ?? 0
                bandClusters.append(BandCluster(bandIdx: bIdx, centroid: centroid, points: compPts, horizontalRadius: maxR))
            }
            clustersPerBand.append(bandClusters)
        }

        // Link clusters vertically across adjacent bands into coherent stem chains!
        var chains: [[BandCluster]] = []
        for bIdx in 0..<clustersPerBand.count {
            for cluster in clustersPerBand[bIdx] {
                var bestChainIdx: Int?
                var bestDist: Float = 0.45 // max horizontal shift per 25 cm band (~60° max lean)
                for (cIdx, chain) in chains.enumerated() {
                    guard let last = chain.last else { continue }
                    let bandGap = bIdx - last.bandIdx
                    guard bandGap >= 1 && bandGap <= 2 else { continue }
                    let distXZ = hypot(cluster.centroid.x - last.centroid.x, cluster.centroid.z - last.centroid.z)
                    let allowed = bestDist * Float(bandGap)
                    if distXZ < allowed {
                        bestDist = distXZ
                        bestChainIdx = cIdx
                    }
                }
                if let idx = bestChainIdx {
                    chains[idx].append(cluster)
                } else {
                    chains.append([cluster])
                }
            }
        }

        // Keep only vertically coherent stems spanning at least 3 height bands (eliminates low shrubs & twigs!)
        let coherentChains = chains.filter { $0.count >= 3 }
        guard !coherentChains.isEmpty else { return nil }

        // Score chains by proximity to the user-aimed reticle ray + anchor (NOT largest/closest cluster!)
        func distanceToAimRay(_ p: SIMD3<Float>) -> Float {
            let v = p - rayOrigin
            let t = max(0, simd_dot(v, rayDir))
            let closest = rayOrigin + rayDir * t
            return simd_distance(p, closest)
        }

        var scoredChains: [(chain: [BandCluster], score: Float, aimDist: Float)] = []
        for chain in coherentChains {
            let allPts = chain.flatMap(\.points)
            var sum = SIMD3<Float>(0, 0, 0)
            for c in chain { sum += c.centroid }
            let meanCenter = sum / Float(chain.count)
            let aimDist = min(distanceToAimRay(meanCenter), simd_distance(meanCenter, anchor))
            let continuityBonus = Float(chain.count) * 0.12
            let pointBonus = min(0.3, Float(allPts.count) / 1000.0)
            // Lower score = better target
            let score = aimDist - continuityBonus - pointBonus
            scoredChains.append((chain, score, aimDist))
        }

        scoredChains.sort { $0.score < $1.score }
        let best = scoredChains[0]

        // Reject if aimed target is too far from any coherent stem (> 1.4 m)
        guard best.aimDist <= 1.4 else { return nil }

        // Fit 3D stem axis through the selected chain's band centroids,
        // skipping the topmost partial band when >= 4 bands exist so tilted cylinders
        // whose top edge cuts across a horizontal band don't bias the axis toward vertical!
        let axisCentroids: [SIMD3<Float>]
        if best.chain.count >= 4 {
            axisCentroids = Array(best.chain.dropFirst(0).dropLast(1)).map(\.centroid)
        } else {
            axisCentroids = best.chain.map(\.centroid)
        }
        let (meanCentroid, axis) = fit3DStemAxis(centroids: axisCentroids)

        // Reject unrealistically tilted non-stem structures (> 45° from vertical)
        guard axis.y >= cos(45.0 * .pi / 180.0) else { return nil }

        // Intersect axis line with ground plane to find stemBaseWorld
        let denom = simd_dot(axis, groundNormal)
        guard abs(denom) > 0.2 else { return nil }
        let tGround = simd_dot(groundPoint - meanCentroid, groundNormal) / denom
        let baseOnGround = meanCentroid + axis * tGround

        // Collect all candidate points within generous stem envelope around fitted axis (excludes competing stems!)
        let maxStemRadius = max(Float(0.65), (best.chain.map(\.horizontalRadius).max() ?? 0.5) + 0.45)
        let stemPoints = candidates.filter { pt in
            let v = pt.position - baseOnGround
            let along = simd_dot(v, axis)
            guard along >= 0.20 && along <= 2.30 else { return false }
            let proj = baseOnGround + axis * along
            return simd_distance(pt.position, proj) <= min(2.35, maxStemRadius)
        }

        return SelectedStem(baseOnGround: baseOnGround, axis: axis, points: stemPoints)
    }

    private static func fit3DStemAxis(centroids: [SIMD3<Float>]) -> (mean: SIMD3<Float>, axis: SIMD3<Float>) {
        var mean = SIMD3<Float>(0, 0, 0)
        for c in centroids { mean += c }
        mean /= Float(centroids.count)

        // Linear regression of X(y) and Z(y) wrt Y (very stable for upright/leaning trunks)
        var sYY: Double = 0, sYX: Double = 0, sYZ: Double = 0
        for c in centroids {
            let dy = Double(c.y - mean.y)
            let dx = Double(c.x - mean.x)
            let dz = Double(c.z - mean.z)
            sYY += dy * dy
            sYX += dy * dx
            sYZ += dy * dz
        }
        guard sYY > 1e-5 else { return (mean, SIMD3<Float>(0, 1, 0)) }
        let slopeX = Float(sYX / sYY)
        let slopeZ = Float(sYZ / sYY)
        var axis = simd_normalize(SIMD3<Float>(slopeX, 1.0, slopeZ))
        if axis.y < 0 { axis = -axis }
        return (mean, axis)
    }

    private static func buildPerpendicularBasis(to axis: SIMD3<Float>) -> (SIMD3<Float>, SIMD3<Float>) {
        let ref = abs(axis.x) < 0.8 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 0, 1)
        let u = simd_normalize(simd_cross(ref, axis))
        let v = simd_normalize(simd_cross(axis, u))
        return (u, v)
    }

    // MARK: - 2D Transverse Cross-Section Circle Fitting (RANSAC + Gauss-Newton Refinement)

    private static func fitCrossSectionAt(
        height: Double,
        sliceOriginWorld: SIMD3<Float>,
        uAxis: SIMD3<Float>,
        vAxis: SIMD3<Float>,
        stemAxis: SIMD3<Float>,
        points: [MeasuredPoint],
        config: Config
    ) -> CrossSectionSlice? {
        var slicePts: [(uv: SIMD2<Double>, vp: UInt16)] = []
        let halfThick = Float(config.sliceHalfThicknessMeters)
        for p in points {
            let rel = p.position - sliceOriginWorld
            let along = simd_dot(rel, stemAxis)
            guard abs(along) <= halfThick else { continue }
            let u = Double(simd_dot(rel, uAxis))
            let v = Double(simd_dot(rel, vAxis))
            slicePts.append((SIMD2<Double>(u, v), p.viewpointIndex))
        }
        guard slicePts.count >= config.minInliersForFit else { return nil }

        let coords = slicePts.map(\.uv)
        let n = coords.count

        // Deterministic RANSAC 2D circle fitting
        var rng = SplitMix64(seed: 0x43495243 ^ UInt64((height * 1000).rounded()))
        var bestCenter = SIMD2<Double>(0, 0)
        var bestRadius = 0.0
        var bestScore = -1.0

        let iterations = min(350, max(120, n * 2))
        for _ in 0..<iterations {
            let i0 = Int(rng.next() % UInt64(n))
            let i1 = Int(rng.next() % UInt64(n))
            let i2 = Int(rng.next() % UInt64(n))
            guard i0 != i1, i1 != i2, i0 != i2 else { continue }

            guard let (c, r) = circumcircle(coords[i0], coords[i1], coords[i2]),
                  r >= config.minRadiusMeters, r <= config.maxRadiusMeters else { continue }

            let tol = max(0.025, min(0.08, r * 0.08))
            var inlierCount = 0
            var errSum = 0.0
            for p in coords {
                let err = abs(hypot(p.x - c.x, p.y - c.y) - r)
                if err <= tol {
                    inlierCount += 1
                    errSum += err
                }
            }
            guard inlierCount >= config.minInliersForFit else { continue }
            // Favor more inliers with tighter radial error
            let score = Double(inlierCount) - (errSum / tol) * 0.35
            if score > bestScore {
                bestScore = score
                bestCenter = c
                bestRadius = r
            }
        }

        guard bestRadius > 0 else { return nil }

        // Collect inliers & refine via geometric Gauss-Newton least-squares!
        let initialTol = max(0.035, min(0.10, bestRadius * 0.12))
        let inliers = coords.filter { abs(hypot($0.x - bestCenter.x, $0.y - bestCenter.y) - bestRadius) <= initialTol }
        guard inliers.count >= config.minInliersForFit else { return nil }

        let (refinedCenter, refinedRadius) = refineCircleGaussNewton(
            points: inliers,
            initialCenter: bestCenter,
            initialRadius: bestRadius,
            minRadius: config.minRadiusMeters,
            maxRadius: config.maxRadiusMeters
        )

        // Final inlier/outlier partition
        let finalTol = max(0.04, min(0.11, refinedRadius * 0.13))
        var finalInliers: [SIMD2<Double>] = []
        var finalOutliers: [SIMD2<Double>] = []
        var sliceViewpoints = Set<UInt16>()
        var sqErrSum = 0.0

        for item in slicePts {
            let err = abs(hypot(item.uv.x - refinedCenter.x, item.uv.y - refinedCenter.y) - refinedRadius)
            if err <= finalTol {
                finalInliers.append(item.uv)
                sliceViewpoints.insert(item.vp)
                sqErrSum += err * err
            } else {
                finalOutliers.append(item.uv)
            }
        }
        guard finalInliers.count >= config.minInliersForFit else { return nil }

        let rms = sqrt(sqErrSum / Double(finalInliers.count))

        // Compute angular bin occupancy (72 bins × 5° = 360°) to separate measured vs inferred arcs!
        let binCount = 72
        let binWidth = (2.0 * .pi) / Double(binCount)
        var occupied = Array(repeating: false, count: binCount)
        var binPoints: [[SIMD2<Double>]] = Array(repeating: [], count: binCount)

        for p in finalInliers {
            var angle = atan2(p.y - refinedCenter.y, p.x - refinedCenter.x)
            if angle < 0 { angle += 2.0 * .pi }
            let bin = min(binCount - 1, max(0, Int(angle / binWidth)))
            occupied[bin] = true
            binPoints[bin].append(p)
        }

        // Fill tiny 1-bin (5°) interior gaps between measured points for clean continuous measured arcs
        var smoothed = occupied
        for i in 0..<binCount {
            if !occupied[i] {
                let prev = occupied[(i - 1 + binCount) % binCount]
                let next = occupied[(i + 1) % binCount]
                if prev && next { smoothed[i] = true }
            }
        }

        let occupiedBins = smoothed.filter { $0 }.count
        let angularCoverageDeg = Double(occupiedBins) * 5.0

        // Extract contiguous measured and inferred arc intervals in [0, 2π]
        let (measuredArcs, inferredArcs) = extractArcIntervals(occupied: smoothed, binWidth: binWidth)

        // Compute actual observed arc polyline perimeter along occupied angular bins (distinct from π × d!)
        var observedArcPerimeter = 0.0
        var prevMean: SIMD2<Double>?
        var prevBinIdx: Int?
        for i in 0..<binCount where !binPoints[i].isEmpty {
            var sum = SIMD2<Double>(0, 0)
            for p in binPoints[i] { sum += p }
            let meanPt = sum / Double(binPoints[i].count)
            if let pm = prevMean, let pb = prevBinIdx, (i - pb) <= 2 {
                observedArcPerimeter += hypot(meanPt.x - pm.x, meanPt.y - pm.y)
            }
            prevMean = meanPt
            prevBinIdx = i
        }

        // Flag irregular/fluted/hollow cross-section if radial residuals are elevated relative to radius
        let irregularityRatio = rms / max(0.05, refinedRadius)
        let isIrregular = (rms > 0.022 && irregularityRatio > 0.048) || rms > 0.040

        return CrossSectionSlice(
            measurementHeightMeters: height,
            sliceThicknessMeters: config.sliceHalfThicknessMeters * 2.0,
            sliceOriginWorld: sliceOriginWorld,
            uAxisWorld: uAxis,
            vAxisWorld: vAxis,
            stemAxisWorld: stemAxis,
            center2D: refinedCenter,
            radiusMeters: refinedRadius,
            inlierPoints2D: finalInliers,
            outlierPoints2D: finalOutliers,
            measuredArcs: measuredArcs,
            inferredArcs: inferredArcs,
            angularCoverageDegrees: angularCoverageDeg,
            residualRMSMeters: rms,
            observedArcPerimeterMeters: observedArcPerimeter,
            isIrregularCrossSection: isIrregular,
            independentViewpointsInSlice: sliceViewpoints.count
        )
    }

    private static func classifyQuality(slice: CrossSectionSlice, config: Config) -> FitQuality {
        let cov = slice.angularCoverageDegrees
        let rms = slice.residualRMSMeters
        let maxRmsForProvisional = max(0.055, slice.radiusMeters * 0.14)

        guard slice.inlierPoints2D.count >= config.minInliersForFit,
              cov >= config.minArcDegreesForProvisional,
              rms <= maxRmsForProvisional else {
            return .insufficient
        }

        // Reject tiny narrow arcs without sufficient independent viewpoints
        if cov < 85.0 && slice.independentViewpointsInSlice < 1 {
            return .insufficient
        }

        if cov >= 210.0 && slice.independentViewpointsInSlice >= 3 && rms <= max(0.025, slice.radiusMeters * 0.055) {
            return .high
        }
        if cov >= 120.0 && slice.independentViewpointsInSlice >= 2 && rms <= max(0.035, slice.radiusMeters * 0.085) {
            return .good
        }
        return .provisional
    }

    private static func circumcircle(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> (SIMD2<Double>, Double)? {
        let d = 2.0 * (a.x * (b.y - c.y) + b.x * (c.y - a.y) + c.x * (a.y - b.y))
        guard abs(d) > 1e-7 else { return nil }
        let a2 = a.x * a.x + a.y * a.y
        let b2 = b.x * b.x + b.y * b.y
        let c2 = c.x * c.x + c.y * c.y
        let ux = (a2 * (b.y - c.y) + b2 * (c.y - a.y) + c2 * (a.y - b.y)) / d
        let uy = (a2 * (c.x - b.x) + b2 * (a.x - c.x) + c2 * (b.x - a.x)) / d
        let center = SIMD2<Double>(ux, uy)
        let r = hypot(a.x - ux, a.y - uy)
        guard r.isFinite else { return nil }
        return (center, r)
    }

    private static func refineCircleGaussNewton(
        points: [SIMD2<Double>],
        initialCenter: SIMD2<Double>,
        initialRadius: Double,
        minRadius: Double,
        maxRadius: Double
    ) -> (SIMD2<Double>, Double) {
        var cx = initialCenter.x
        var cy = initialCenter.y
        var r = initialRadius

        // Levenberg-Marquardt damped Gauss-Newton on geometric radial residual: e_i = sqrt((x-cx)^2+(y-cy)^2) - r
        var lambda = 1e-3
        for _ in 0..<12 {
            var jtj00 = lambda, jtj01 = 0.0, jtj02 = 0.0
            var jtj11 = lambda, jtj12 = 0.0, jtj22 = lambda
            var g0 = 0.0, g1 = 0.0, g2 = 0.0

            for p in points {
                let dx = p.x - cx
                let dy = p.y - cy
                let dist = hypot(dx, dy)
                guard dist > 1e-6 else { continue }
                let residual = dist - r
                let j0 = -dx / dist
                let j1 = -dy / dist
                let j2 = -1.0

                jtj00 += j0 * j0; jtj01 += j0 * j1; jtj02 += j0 * j2
                jtj11 += j1 * j1; jtj12 += j1 * j2
                jtj22 += j2 * j2

                g0 += j0 * residual
                g1 += j1 * residual
                g2 += j2 * residual
            }

            guard let delta = solve3x3Symmetric(
                a00: jtj00, a01: jtj01, a02: jtj02,
                a11: jtj11, a12: jtj12, a22: jtj22,
                b0: -g0, b1: -g1, b2: -g2
            ) else { break }

            let nextR = r + delta.2
            guard nextR >= minRadius, nextR <= maxRadius,
                  abs(delta.0) < 0.5, abs(delta.1) < 0.5 else {
                lambda *= 10.0
                continue
            }
            cx += delta.0
            cy += delta.1
            r = nextR
            if hypot(delta.0, delta.1) + abs(delta.2) < 1e-5 { break }
        }
        return (SIMD2<Double>(cx, cy), r)
    }

    private static func solve3x3Symmetric(
        a00: Double, a01: Double, a02: Double,
        a11: Double, a12: Double, a22: Double,
        b0: Double, b1: Double, b2: Double
    ) -> (Double, Double, Double)? {
        let det = a00 * (a11 * a22 - a12 * a12)
            - a01 * (a01 * a22 - a12 * a02)
            + a02 * (a01 * a12 - a11 * a02)
        guard abs(det) > 1e-12 else { return nil }
        let x0 = (b0 * (a11 * a22 - a12 * a12) - a01 * (b1 * a22 - a12 * b2) + a02 * (b1 * a12 - a11 * b2)) / det
        let x1 = (a00 * (b1 * a22 - a12 * b2) - b0 * (a01 * a22 - a12 * a02) + a02 * (a01 * b2 - b1 * a02)) / det
        let x2 = (a00 * (a11 * b2 - b1 * a12) - a01 * (a01 * b2 - b1 * a02) + b0 * (a01 * a12 - a11 * a02)) / det
        guard x0.isFinite, x1.isFinite, x2.isFinite else { return nil }
        return (x0, x1, x2)
    }

    private static func extractArcIntervals(occupied: [Bool], binWidth: Double) -> ([ArcInterval], [ArcInterval]) {
        let n = occupied.count
        var measured: [ArcInterval] = []
        var inferred: [ArcInterval] = []
        var i = 0
        while i < n {
            let state = occupied[i]
            let start = i
            while i < n && occupied[i] == state { i += 1 }
            let interval = ArcInterval(startRadians: Double(start) * binWidth, endRadians: Double(i) * binWidth)
            if state {
                measured.append(interval)
            } else {
                inferred.append(interval)
            }
        }
        return (measured, inferred)
    }
}

/// Deterministic PRNG for reproducible RANSAC tests.
private struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
