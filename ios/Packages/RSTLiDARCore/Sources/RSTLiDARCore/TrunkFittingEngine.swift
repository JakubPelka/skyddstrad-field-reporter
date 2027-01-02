import Foundation
import simd

// MARK: - Height Protocol, Quality, Guidance & Shared 2D/3D Fit Result

public enum MeasurementHeightMode: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Standard forestry DBH at 1.3 m above ground base (dendrometric default).
    case dbh130cm = "DBH 1,3 m"
    /// Naturvårdsverket veteran-tree option: narrowest clear single-stem waist below a fork/burl (0.8–1.3 m).
    case narrowestUpTo130cm = "Smalast ≤ 1,3 m"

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
    case noSuitableTrunkCandidate
    case belowMinimumDiameterFilter(detectedDiameterCm: Int, minDiameterCm: Int)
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
        case .noSuitableTrunkCandidate:
            return "Inga lämpliga stamkandidater hittades – rikta kameran mot en tydlig trädstam."
        case .belowMinimumDiameterFilter(let detected, let minD):
            let estCirc = Int((Double(detected) * .pi).rounded())
            return "Stam hittad (Ø \(detected) cm / ~\(estCirc) cm omkrets), under valt minimifilter (≥ \(minD) cm Ø). Ändra eller stäng av filtret om du vill mäta klenare stammar."
        case .moveCloserOrAimAtTrunk:
            return "Otillräcklig stamgeometri – rikta mot stammen och rör dig långsamt."
        case .ambiguousTarget:
            return "Flera stammar eller sly i vägen – sikta tydligare på målstammen."
        case .keepSweepingForCoverage:
            return "Behöver lite tydligare stamkontur – sikta rakt på stammen (eller svep lätt åt sidan)."
        case .moveAroundAnotherSide:
            return "Preliminärt mått klart – kontrollera att ringen följer stammen, tryck Slutför eller visa en sida till."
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
    public let lineFitRMSMeters: Double
    public let observedArcPerimeterMeters: Double
    public let isIrregularCrossSection: Bool
    public let independentViewpointsInSlice: Int
    public let hasBothSilhouettePoles: Bool
}

/// Complete on-device trunk measurement result linking 3D cylinder geometry, 2D slice,
/// numeric circumference/diameter, uncertainty, irregularity qualification, and SST threshold caution.
public struct TrunkFitResult: Equatable, Sendable {
    public let quality: FitQuality
    /// Transparent 0–100% geometric confidence score (strictly 0% when no valid cylindrical trunk is detected).
    public let confidencePercent: Int
    public let guidance: ScanGuidance
    /// Optional concise Swedish reason when a non-trunk surface (flat wall, room corner, meadow) was rejected.
    public let rejectionReason: String?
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
    /// Optional real-time RGB-width + LiDAR-center-depth silhouette observation fused into this fit.
    public let rgbObservation: RGBTrunkObservation?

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
        viewpoints: Int,
        rejectionReason: String? = nil,
        rgbObservation: RGBTrunkObservation? = nil
    ) -> TrunkFitResult {
        TrunkFitResult(
            quality: .insufficient,
            confidencePercent: 0,
            guidance: guidance,
            rejectionReason: rejectionReason,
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
            independentViewpoints: viewpoints,
            rgbObservation: rgbObservation
        )
    }
}

// MARK: - Deterministic On-Device Trunk Segmentation & Robust Fitting Engine

public enum TrunkFittingEngine {
    public struct Config: Sendable {
        /// Sweden's thickest tree (Kvilleken / Rumskullaeken, ~14.0 m circumference ≈ 4.46 m diameter).
        public static let swedenLargestTreeDiameterMeters: Double = 14.0 / .pi
        /// Upper diameter limit = Sweden's largest tree + 10% (4.90 m diameter → 2.45 m radius, ~1540 cm circumference).
        public static let defaultMaxDiameterMeters: Double = 4.90
        /// Naturvårdsverket SST hollow-tree minimum criterion (40 cm Ø / 126 cm circumference).
        public static let sstMinCriterionDiameterCm: Double = 40.0
        /// Default user-configurable lower diameter filter: -20% from the 40 cm SST criterion (32 cm Ø / ~101 cm circumference).
        public static let defaultLowerFilterDiameterCm: Double = 32.0
        /// Absolute physical lower detection limit when the user disables the minimum filter (10 cm Ø / ~31 cm circumference).
        public static let unfilteredMinDiameterCm: Double = 10.0

        /// Physical sensor floor radius (5 cm → 10 cm Ø) so smaller stems can still be detected and cleanly explained if filtered out.
        public var minRadiusMeters: Double = 0.05
        /// Upper radius limit: Kvilleken (~4.46 m Ø) + 10% = 4.90 m Ø → 2.45 m radius.
        public var maxRadiusMeters: Double = 2.45
        /// Optional user-configurable minimum diameter filter in cm (`nil` = disabled / free measurement mode).
        /// Defaults to 32 cm Ø (-20% below the 40 cm skyddsvärda träd threshold).
        public var minFilterDiameterCm: Double? = Config.defaultLowerFilterDiameterCm
        public var sliceHalfThicknessMeters: Double = 0.05 // 10 cm slice thickness
        public var targetCorridorRadiusMeters: Double = 2.9
        public var minArcDegreesForProvisional: Double = 55.0
        public var minInliersForFit: Int = 20

        public init(
            minFilterDiameterCm: Double? = Config.defaultLowerFilterDiameterCm,
            maxRadiusMeters: Double = Config.defaultMaxDiameterMeters / 2.0
        ) {
            self.minFilterDiameterCm = minFilterDiameterCm
            self.maxRadiusMeters = maxRadiusMeters
        }
    }

    /// Fits a ground-referenced, reticle-targeted dominant cylindrical stem and extracts the
    /// perpendicular cross-section at DBH (1.3 m) or narrowest single-stem section ≤ 1.3 m.
    ///
    /// Completely deterministic (fixed-seed RANSAC) so Stage A unit tests are 100% reproducible.
    public static func candidateQualityScore(_ fit: TrunkFitResult) -> Double {
        guard fit.isValid else { return -1.0 }
        var score = Double(fit.confidencePercent)
        // Reward verified dual-edge RGB+LiDAR lock (field-validated ±0.5–2.5 cm precision)
        if let rgb = fit.rgbObservation, rgb.bothEdgesDepthVerified {
            if rgb.confidence >= 0.85 {
                score += 14.0 * rgb.confidence
            } else if rgb.confidence >= 0.65 {
                score += 6.0 * rgb.confidence
            }
        }
        // Reward real geometric coverage & multi-viewpoint walk-around
        score += 0.12 * min(240.0, fit.angularCoverageDegrees)
        score += 3.5 * Double(min(5, fit.independentViewpoints))
        // Penalize noisy residual RMS or irregular cross-section
        if let rms = fit.residualRMSCm {
            score -= 4.0 * max(0.0, rms - 1.2)
        }
        if fit.isIrregularCrossSection {
            score -= 5.0
        }
        return score
    }

    /// Best-fit ratchet deciding whether a new background fit should replace the currently locked
    /// best measurement displayed on the tree. Prevents live value flickering and ensures the user
    /// never has to "hunt" for the best moment before tapping Finish.
    public static func shouldPromoteCandidate(_ candidate: TrunkFitResult, over currentBest: TrunkFitResult?) -> Bool {
        guard candidate.isValid else { return false }
        guard let best = currentBest, best.isValid else { return true }
        let newScore = candidateQualityScore(candidate)
        let oldScore = candidateQualityScore(best)
        // Promote on clear overall quality gain (avoids micro-jitter)
        if newScore >= oldScore + 2.5 {
            return true
        }
        // Also promote when the user genuinely walked further around the trunk (+20° real arc coverage)
        // without degrading overall fit quality noticeably.
        if newScore >= oldScore - 1.5 && candidate.angularCoverageDegrees >= best.angularCoverageDegrees + 20.0 {
            return true
        }
        return false
    }

    public static func fit(
        points: [MeasuredPoint],
        targetRayOrigin: SIMD3<Float>,
        targetRayDirection: SIMD3<Float>,
        targetFocusPoint: SIMD3<Float>? = nil,
        cameraPositions: [SIMD3<Float>] = [],
        rgbObservation: RGBTrunkObservation? = nil,
        heightMode: MeasurementHeightMode = .dbh130cm,
        config: Config = Config()
    ) -> TrunkFitResult {
        let totalViewpoints = Set(points.map(\.viewpointIndex)).count
        guard points.count >= 60 else {
            return .empty(guidance: .aimAtTrunkAndGround, heightMode: heightMode, totalPoints: points.count, viewpoints: totalViewpoints)
        }

        let rayDir = simd_length(targetRayDirection) > 1e-5
            ? simd_normalize(targetRayDirection)
            : SIMD3<Float>(0, 0, -1)

        // Prefer high-confidence returns for stem segmentation & circle fitting when abundant
        // (eliminates ~80% of medium-confidence twig/bush/flying-pixel clutter around real trunks,
        // while keeping full point cloud for ground estimation & LAS export!).
        let highConfidencePoints = points.filter { $0.confidence == .high }
        let stemSourcePoints = highConfidencePoints.count >= 250 ? highConfidencePoints : points

        // 1. Determine aim focus anchor (explicit hit point, or median of coherent points near the reticle ray)
        guard let anchor = resolveAimAnchor(
            points: stemSourcePoints,
            rayOrigin: targetRayOrigin,
            rayDir: rayDir,
            explicitFocus: targetFocusPoint
        ) ?? resolveAimAnchor(
            points: points,
            rayOrigin: targetRayOrigin,
            rayDir: rayDir,
            explicitFocus: targetFocusPoint
        ) else {
            let noCandidate = points.count >= 180
            return .empty(
                guidance: noCandidate ? .noSuitableTrunkCandidate : .moveCloserOrAimAtTrunk,
                heightMode: heightMode,
                totalPoints: points.count,
                viewpoints: totalViewpoints,
                rejectionReason: noCandidate ? "Ingen tydlig trädstam i siktlinjen" : nil
            )
        }

        // 2. Estimate local ground reference around the aimed trunk base (uses all points since grass/soil can be medium confidence)
        let groundOutcome = estimateGroundPlane(points: points, around: anchor)
        guard case .found(let ground) = groundOutcome else {
            if case .flatGroundOnly = groundOutcome {
                return .empty(
                    guidance: .noSuitableTrunkCandidate,
                    heightMode: heightMode,
                    totalPoints: points.count,
                    viewpoints: totalViewpoints,
                    rejectionReason: "Endast plan mark/äng utan upprätt stam"
                )
            }
            return .empty(guidance: .includeGroundBase, heightMode: heightMode, totalPoints: points.count, viewpoints: totalViewpoints)
        }

        // 3. Multi-band connected stem candidate selection up to 2.80 m (clean upper trunk above bushes!)
        let localCandidates = stemSourcePoints.filter { pt in
            let dXZ = hypot(Double(pt.position.x - anchor.x), Double(pt.position.z - anchor.z))
            guard dXZ <= config.targetCorridorRadiusMeters else { return false }
            let h = heightAbovePlane(pt.position, planePoint: ground.point, planeNormal: ground.normal)
            return h >= 0.25 && h <= 2.80
        }

        guard localCandidates.count >= 40 else {
            return .empty(
                guidance: points.count >= 150 ? .noSuitableTrunkCandidate : .moveCloserOrAimAtTrunk,
                heightMode: heightMode,
                totalPoints: points.count,
                viewpoints: totalViewpoints,
                rejectionReason: points.count >= 150 ? "Ingen upprätt stam ovanför marken" : nil
            )
        }

        guard let initialStem = selectDominantTargetStem(
            candidates: localCandidates,
            groundPoint: ground.point,
            groundNormal: ground.normal,
            rayOrigin: targetRayOrigin,
            rayDir: rayDir,
            anchor: anchor
        ) else {
            return .empty(
                guidance: points.count >= 150 ? .noSuitableTrunkCandidate : .ambiguousTarget,
                heightMode: heightMode,
                totalPoints: points.count,
                viewpoints: totalViewpoints,
                rejectionReason: points.count >= 150 ? "Ingen sammanhängande upprätt stam" : nil
            )
        }

        // 4. Pass 1: Robust 3D stem axis & consensus radius from convex circle centers across heights 0.55–2.65 m!
        // This prevents flanking bushes/twigs at lower heights from tilting the stem axis or dragging the circle outward.
        let refinedStem = refineStemAxisFromCircleCenters(
            initialStem: initialStem,
            candidates: localCandidates,
            groundPoint: ground.point,
            groundNormal: ground.normal,
            targetRayOrigin: targetRayOrigin,
            cameraPositions: cameraPositions,
            rgbObservation: rgbObservation,
            config: config
        )

        let stemAxis = refinedStem.axis
        let stemBase = refinedStem.baseOnGround
        let stemPoints = refinedStem.points
        let expectedRadius = refinedStem.consensusRadius
        let tiltRad = acos(min(1.0, max(-1.0, Double(simd_dot(stemAxis, SIMD3<Float>(0, 1, 0))))))
        let tiltDeg = tiltRad * 180.0 / .pi

        // Orthonormal transverse slice axes (uAxis, vAxis) perpendicular to refined stemAxis
        let (uAxis, vAxis) = buildPerpendicularBasis(to: stemAxis)

        // 5. Pass 2: Global multi-height evaluation across the clean stem band (0.80–2.00 m for DBH 1.3 m;
        // 0.80–1.30 m for narrowest ≤ 1.3 m). Evaluating the whole 0.80–2.00 m stem prevents a single bush,
        // knot, or occlusion right at 1.30 m from ruining DBH!
        let candidateHeights: [Double]
        switch heightMode {
        case .dbh130cm:
            candidateHeights = [0.80, 0.95, 1.10, 1.25, 1.30, 1.45, 1.60, 1.80, 2.00]
        case .narrowestUpTo130cm:
            candidateHeights = [0.80, 0.90, 1.00, 1.10, 1.20, 1.30]
        }

        struct HeightFit {
            let height: Double
            let slice: CrossSectionSlice
            let quality: FitQuality
        }

        var validFits: [HeightFit] = []
        var bestInsufficientSlice: CrossSectionSlice?
        var rejectionReasons: [String] = []

        for h in candidateHeights {
            let sliceCenterWorld = stemBase + stemAxis * Float(h)
            switch fitCrossSectionAt(
                height: h,
                sliceOriginWorld: sliceCenterWorld,
                uAxis: uAxis,
                vAxis: vAxis,
                stemAxis: stemAxis,
                points: stemPoints,
                targetRayOrigin: targetRayOrigin,
                cameraPositions: cameraPositions,
                rgbObservation: rgbObservation,
                expectedCenter2D: expectedRadius != nil ? SIMD2<Double>(0, 0) : nil,
                expectedRadius: expectedRadius,
                config: config
            ) {
            case .fitted(let slice):
                let q = classifyQuality(slice: slice, config: config)
                if q.isCommittable {
                    validFits.append(HeightFit(height: h, slice: slice, quality: q))
                } else if bestInsufficientSlice == nil || slice.angularCoverageDegrees > (bestInsufficientSlice?.angularCoverageDegrees ?? 0) {
                    bestInsufficientSlice = slice
                }
            case .rejectedNonCylindrical(let reason):
                rejectionReasons.append(reason)
            case .insufficientPoints:
                break
            }
        }

        // 6. Multi-height vertical cylindrical coherence + robust Huber taper estimation (0.80–2.00 m)!
        var coherentFits: [HeightFit] = []
        var multiHeightAgreementScore: Double = 0.0

        if heightMode == .narrowestUpTo130cm {
            // Also check upper clean support slices (1.50 m, 1.75 m) when bushes occlude lower bands
            var allCheckSlices = validFits.map { ($0.height, $0.slice) }
            if validFits.count < 3 {
                for sh in [1.50, 1.75, 2.00] {
                    let supportOrigin = stemBase + stemAxis * Float(sh)
                    if case .fitted(let supportSlice) = fitCrossSectionAt(
                        height: sh,
                        sliceOriginWorld: supportOrigin,
                        uAxis: uAxis,
                        vAxis: vAxis,
                        stemAxis: stemAxis,
                        points: stemPoints,
                        targetRayOrigin: targetRayOrigin,
                        cameraPositions: cameraPositions,
                        rgbObservation: rgbObservation,
                        expectedCenter2D: expectedRadius != nil ? SIMD2<Double>(0, 0) : nil,
                        expectedRadius: expectedRadius,
                        config: config
                    ) {
                        allCheckSlices.append((sh, supportSlice))
                    }
                }
            }
            for fitCandidate in validFits {
                let peers = allCheckSlices.filter { other in
                    abs(other.0 - fitCandidate.height) >= 0.28 &&
                    areSlicesCoherent(fitCandidate.slice, other.1)
                }
                if !peers.isEmpty {
                    coherentFits.append(fitCandidate)
                }
            }
            if !coherentFits.isEmpty {
                multiHeightAgreementScore = min(1.0, Double(coherentFits.count) / 4.0)
            } else if !validFits.isEmpty {
                rejectionReasons.append("Saknar cylindrisk kontinuitet längs stammen")
            }
        } else {
            // DBH 1.3 m mode: keep every slice in 0.80–2.00 m that has at least one coherent peer >= 0.28 m away
            for fitCandidate in validFits {
                let peers = validFits.filter { other in
                    abs(other.height - fitCandidate.height) >= 0.28 &&
                    areSlicesCoherent(fitCandidate.slice, other.slice)
                }
                if !peers.isEmpty {
                    coherentFits.append(fitCandidate)
                }
            }

            if !coherentFits.isEmpty {
                multiHeightAgreementScore = min(1.0, Double(coherentFits.count) / 5.0)
                // Fit robust Huber linear taper `R(h) = R_130 + slope * (h - 1.30)` across clean 0.80–2.00 m slices
                // so a bush, knot, or LiDAR noise right at 1.30 m is automatically overridden by the clean stem!
                let taperModel = fitRobustMultiHeightTaper(
                    slices: coherentFits.map { ($0.height, $0.slice) },
                    targetHeight: 1.30,
                    config: config
                )
                let directDBH = coherentFits.first(where: { abs($0.height - 1.30) < 0.03 })

                if let dbh = directDBH {
                    if let taper = taperModel, taper.cleanCount >= 3 {
                        let rDirect = dbh.slice.radiusMeters
                        let rGlobal = taper.radiusAtTarget
                        let diff = abs(rDirect - rGlobal)
                        let outlierThresh = max(0.035, 2.5 * taper.madMeters)
                        // Preserve genuine high-precision stem forks/swellings (360° ultra-tight RMS <= 1.0 cm)
                        let isUltraPreciseDirect = dbh.slice.angularCoverageDegrees >= 200.0 && dbh.slice.residualRMSMeters <= 0.010

                        if diff > outlierThresh && !isUltraPreciseDirect {
                            // 1.30 m slice was distorted by a bush/knot -> replace with globally robust taper DBH!
                            let rebuilt = rebuildSliceAtHeight(
                                height: 1.30,
                                sliceOriginWorld: stemBase + stemAxis * 1.30,
                                uAxis: uAxis,
                                vAxis: vAxis,
                                stemAxis: stemAxis,
                                center2D: taper.centerAtTarget2D,
                                radiusMeters: rGlobal,
                                points: stemPoints,
                                fallbackReferenceSlice: dbh.slice,
                                config: config
                            )
                            coherentFits = [HeightFit(height: 1.30, slice: rebuilt, quality: min(dbh.quality, .good))]
                        } else if diff <= 0.05 && !isUltraPreciseDirect {
                            // Smooth precision-weighted fusion reduces single-slice LiDAR depth jitter cleanly
                            let rBlended = 0.55 * rDirect + 0.45 * rGlobal
                            let cBlended = dbh.slice.center2D * 0.65 + taper.centerAtTarget2D * 0.35
                            let rebuilt = rebuildSliceAtHeight(
                                height: 1.30,
                                sliceOriginWorld: stemBase + stemAxis * 1.30,
                                uAxis: uAxis,
                                vAxis: vAxis,
                                stemAxis: stemAxis,
                                center2D: cBlended,
                                radiusMeters: rBlended,
                                points: stemPoints,
                                fallbackReferenceSlice: dbh.slice,
                                config: config
                            )
                            coherentFits = [HeightFit(height: 1.30, slice: rebuilt, quality: dbh.quality)]
                        } else {
                            coherentFits = [dbh]
                        }
                    } else {
                        coherentFits = [dbh]
                    }
                } else if let taper = taperModel, taper.cleanCount >= 3, taper.heightSpanMeters >= 0.40 {
                    // 1.30 m itself was occluded by a dense bush/branch, while >= 3 clean heights across 0.80–2.00 m
                    // defined a rock-solid cylinder -> interpolate exact DBH at 1.30 m honestly from the global stem!
                    let bestPeer = coherentFits.max { $0.slice.angularCoverageDegrees < $1.slice.angularCoverageDegrees }!
                    let rebuilt = rebuildSliceAtHeight(
                        height: 1.30,
                        sliceOriginWorld: stemBase + stemAxis * 1.30,
                        uAxis: uAxis,
                        vAxis: vAxis,
                        stemAxis: stemAxis,
                        center2D: taper.centerAtTarget2D,
                        radiusMeters: taper.radiusAtTarget,
                        points: stemPoints,
                        fallbackReferenceSlice: bestPeer.slice,
                        config: config
                    )
                    // Cap quality at .good when 1.30 m was reconstructed from surrounding heights
                    coherentFits = [HeightFit(height: 1.30, slice: rebuilt, quality: min(bestPeer.quality, .good))]
                } else {
                    // Fallback: pick clean coherent height closest to 1.30 m
                    let nearest = coherentFits.min { abs($0.height - 1.30) < abs($1.height - 1.30) }!
                    coherentFits = [nearest]
                }
            } else if !validFits.isEmpty {
                rejectionReasons.append("Saknar cylindrisk kontinuitet längs stammen")
            }
        }

        guard !coherentFits.isEmpty else {
            // If geometric filters actively rejected non-cylindrical shapes (flat walls, room corners, sharp corners),
            // NEVER leak a phantom slice and explicitly inform the user that no suitable trunk candidate was found!
            if !rejectionReasons.isEmpty && bestInsufficientSlice == nil {
                let dominantReason = mostFrequentReason(rejectionReasons)
                return .empty(
                    guidance: .noSuitableTrunkCandidate,
                    heightMode: heightMode,
                    totalPoints: points.count,
                    viewpoints: totalViewpoints,
                    rejectionReason: dominantReason
                )
            }

            let cov = bestInsufficientSlice?.angularCoverageDegrees ?? 0
            return TrunkFitResult(
                quality: .insufficient,
                confidencePercent: 0,
                guidance: cov > 15 ? .keepSweepingForCoverage : (points.count >= 180 ? .noSuitableTrunkCandidate : .moveCloserOrAimAtTrunk),
                rejectionReason: cov <= 15 && points.count >= 180 ? "Ingen tydlig rund stamform hittades" : nil,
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
                independentViewpoints: totalViewpoints,
                rgbObservation: rgbObservation
            )
        }

        // Choose final slice:
        // - For DBH: the 1.30 m slice.
        // - For narrowest <= 1.3 m: default to 1.30 m (standard dendrometric taper decreases upward!),
        //   only dropping to a lower waist (0.80–1.20 m) if it is clearly narrower (> 6% smaller radius, e.g. below a fork/burl)
        //   with at least comparable angular coverage so noisy low partial arcs never falsely undercut DBH.
        let chosen: HeightFit
        if heightMode == .narrowestUpTo130cm {
            if let dbhCandidate = coherentFits.first(where: { abs($0.height - 1.30) < 0.05 }) {
                let clearlyNarrowerLower = coherentFits.filter { cand in
                    cand.height < 1.25 &&
                    cand.slice.radiusMeters < dbhCandidate.slice.radiusMeters * 0.94 &&
                    cand.slice.angularCoverageDegrees >= min(110.0, dbhCandidate.slice.angularCoverageDegrees - 10.0)
                }
                chosen = clearlyNarrowerLower.min { $0.slice.radiusMeters < $1.slice.radiusMeters } ?? dbhCandidate
            } else {
                let wellCovered = coherentFits.filter { $0.slice.angularCoverageDegrees >= 95.0 }
                let pool = wellCovered.isEmpty ? coherentFits : wellCovered
                chosen = pool.min { $0.slice.radiusMeters < $1.slice.radiusMeters }!
            }
        } else {
            chosen = coherentFits[0]
        }

        let slice = chosen.slice
        let quality = chosen.quality
        let diameterCm = slice.radiusMeters * 2.0 * 100.0
        let circumferenceCm = 2.0 * .pi * slice.radiusMeters * 100.0
        let rmsCm = slice.residualRMSMeters * 100.0
        let observedArcCm = slice.observedArcPerimeterMeters * 100.0

        // Apply optional user-configurable lower diameter filter (default: 32 cm Ø = -20% from 40 cm SST criterion;
        // nil = disabled so user can freely measure thinner trees/saplings too!)
        if let minFilterCm = config.minFilterDiameterCm, diameterCm < minFilterCm {
            let detInt = Int(diameterCm.rounded())
            let minInt = Int(minFilterCm.rounded())
            return .empty(
                guidance: .belowMinimumDiameterFilter(detectedDiameterCm: detInt, minDiameterCm: minInt),
                heightMode: heightMode,
                totalPoints: points.count,
                viewpoints: totalViewpoints,
                rejectionReason: "Under valt minimifilter (Ø \(detInt) cm < \(minInt) cm)"
            )
        }

        // Compute honest geometric confidence percentage (0–99%)
        let confidencePercent = computeConfidencePercent(
            slice: slice,
            quality: quality,
            multiHeightScore: multiHeightAgreementScore
        )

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
            confidencePercent: confidencePercent,
            guidance: guidance,
            rejectionReason: nil,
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
            independentViewpoints: max(totalViewpoints, slice.independentViewpointsInSlice),
            rgbObservation: rgbObservation
        )
    }

    /// Classifies every measured point into standard ASPRS LAS classes using the fitted ground plane
    /// and 3D stem cylinder (`2 = Ground/Mark`, `5 = Tree Stem/Stam`, `3 = Low Veg/Sly`, `1 = Unclassified/Övrigt`).
    /// Never adds, removes, or alters any 3D coordinates or RGB colors.
    public static func classifyPoints(_ points: [MeasuredPoint], using fit: TrunkFitResult) -> [MeasuredPoint] {
        guard !points.isEmpty else { return [] }
        let groundPt = fit.groundPointWorld
        let groundNorm = fit.groundNormalWorld.map { simd_normalize($0) }
        let hasStem = fit.isValid && fit.stemBaseWorld != nil && fit.stemAxisWorld != nil && fit.slice != nil
        let stemBase = fit.stemBaseWorld ?? .zero
        let stemAxis = fit.stemAxisWorld.map { simd_normalize($0) } ?? SIMD3<Float>(0, 1, 0)
        let stemRadius = Float(fit.slice?.radiusMeters ?? 0)
        let maxStemHeight = Float(max(3.6, (fit.fittedCylinderHeightMeters ?? 2.2) + 1.6))

        var out: [MeasuredPoint] = []
        out.reserveCapacity(points.count)

        for var pt in points {
            var hGround: Float = 0.5
            if let gp = groundPt, let gn = groundNorm {
                hGround = simd_dot(pt.position - gp, gn)
            }

            if hasStem {
                let rel = pt.position - stemBase
                let along = simd_dot(rel, stemAxis)
                let proj = stemBase + stemAxis * along
                let radialDist = simd_distance(pt.position, proj)

                // Adaptive radial bark shell: accounts for bark roughness, minor taper, and root flare near base
                let baseMargin = max(Float(0.08), min(Float(0.24), stemRadius * 0.26))
                let rootFlareBonus: Float = along < 0.55 ? (0.55 - max(0, along)) * 0.35 : 0
                let crownBonus: Float = along > 2.2 ? (along - 2.2) * 0.12 : 0
                let outerLimit = stemRadius + baseMargin + rootFlareBonus + crownBonus
                let innerLimit = max(Float(0), stemRadius - max(Float(0.14), stemRadius * 0.35))

                if along >= 0.10 && along <= maxStemHeight && radialDist <= outerLimit && radialDist >= innerLimit {
                    pt.classification = .stem
                } else if groundPt != nil && abs(hGround) <= 0.14 {
                    pt.classification = .ground
                } else if along > 0.10 && along <= 2.30 && radialDist <= stemRadius + 1.85 {
                    pt.classification = .lowVegetation
                } else {
                    pt.classification = .unclassified
                }
            } else if groundPt != nil && abs(hGround) <= 0.14 {
                pt.classification = .ground
            } else {
                pt.classification = .unclassified
            }
            out.append(pt)
        }
        return out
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

    private enum GroundPlaneOutcome {
        case found(GroundPlane)
        case flatGroundOnly
        case missingGround
    }

    private static func estimateGroundPlane(points: [MeasuredPoint], around anchor: SIMD3<Float>) -> GroundPlaneOutcome {
        // Points within 2.5 m horizontal radius of the aimed trunk
        let nearby = points.filter {
            hypot(Double($0.position.x - anchor.x), Double($0.position.z - anchor.z)) <= 2.5
        }
        guard nearby.count >= 30 else { return .missingGround }

        let ys = nearby.map { $0.position.y }.sorted()
        let p5 = ys[Int(Double(ys.count) * 0.05)]
        let p95 = ys[Int(Double(ys.count) * 0.95)]
        let verticalSpan = p95 - p5
        // Must span at least 0.75 m vertically so we don't mistake a flat meadow/floor or bare trunk without ground
        if verticalSpan < 0.75 {
            let minX = nearby.map(\.position.x).min() ?? 0
            let maxX = nearby.map(\.position.x).max() ?? 0
            let minZ = nearby.map(\.position.z).min() ?? 0
            let maxZ = nearby.map(\.position.z).max() ?? 0
            let horizontalSpread = hypot(Double(maxX - minX), Double(maxZ - minZ))
            // Pure flat ground / meadow / floor: wide horizontal plane with virtually no vertical structure!
            if verticalSpan < 0.40 && horizontalSpread >= 1.0 {
                return .flatGroundOnly
            }
            return .missingGround
        }

        // Select bottom band near p5 (within +0.30 m of lowest 5th percentile)
        let groundCandidates = nearby.filter { $0.position.y <= p5 + 0.30 }
        guard groundCandidates.count >= 18 else { return .missingGround }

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

        guard bestInliers >= 12 else { return .missingGround }
        // Verify ground extends horizontally at least 0.40 m (not just a single trunk foot point)
        let inliers = groundCandidates.filter { abs(simd_dot($0.position - bestPoint, bestNormal)) <= 0.06 }
        let minX = inliers.map(\.position.x).min() ?? 0
        let maxX = inliers.map(\.position.x).max() ?? 0
        let minZ = inliers.map(\.position.z).min() ?? 0
        let maxZ = inliers.map(\.position.z).max() ?? 0
        let spread = hypot(Double(maxX - minX), Double(maxZ - minZ))
        guard spread >= 0.40 else { return .missingGround }

        // Project anchor vertically onto ground plane
        let t = simd_dot(bestPoint - anchor, bestNormal) / max(0.2, bestNormal.y)
        let groundUnderAnchor = SIMD3<Float>(anchor.x, anchor.y + t, anchor.z)
        return .found(GroundPlane(point: groundUnderAnchor, normal: bestNormal))
    }

    private static func heightAbovePlane(_ p: SIMD3<Float>, planePoint: SIMD3<Float>, planeNormal: SIMD3<Float>) -> Double {
        Double(simd_dot(p - planePoint, planeNormal))
    }

    // MARK: - Multi-Band Target Stem Selection (Clutter & Neighbouring Stem Rejection)

    private struct SelectedStem {
        let baseOnGround: SIMD3<Float>
        let axis: SIMD3<Float>
        let points: [MeasuredPoint]
        let consensusRadius: Double?
    }

    /// Pass-1 robust stem axis estimation using 3D RANSAC consensus across convex 2D circle centers
    /// sampled from 0.60 m up to 2.60 m (so clean upper bark overrides lower bush/twig clutter!).
    private static func refineStemAxisFromCircleCenters(
        initialStem: SelectedStem,
        candidates: [MeasuredPoint],
        groundPoint: SIMD3<Float>,
        groundNormal: SIMD3<Float>,
        targetRayOrigin: SIMD3<Float>,
        cameraPositions: [SIMD3<Float>],
        rgbObservation: RGBTrunkObservation?,
        config: Config
    ) -> SelectedStem {
        // Probe with true gravity vertical first (ARKit IMU gravity-aligned Y-up!)
        let verticalAxis = SIMD3<Float>(0, 1, 0)
        let (uVert, vVert) = buildPerpendicularBasis(to: verticalAxis)
        let probeHeights: [Double] = [0.60, 0.80, 1.00, 1.20, 1.40, 1.60, 1.80, 2.00, 2.20, 2.40, 2.60]

        struct ProbeCenter {
            let height: Double
            let centerWorld: SIMD3<Float>
            let radius: Double
            let inliers: Int
        }

        var probes: [ProbeCenter] = []
        for h in probeHeights {
            let origin = initialStem.baseOnGround + verticalAxis * Float(h)
            if case .fitted(let slice) = fitCrossSectionAt(
                height: h,
                sliceOriginWorld: origin,
                uAxis: uVert,
                vAxis: vVert,
                stemAxis: verticalAxis,
                points: initialStem.points,
                targetRayOrigin: targetRayOrigin,
                cameraPositions: cameraPositions,
                rgbObservation: rgbObservation,
                expectedCenter2D: nil,
                expectedRadius: nil,
                config: config
            ) {
                let cw = slice.sliceOriginWorld
                    + slice.uAxisWorld * Float(slice.center2D.x)
                    + slice.vAxisWorld * Float(slice.center2D.y)
                probes.append(ProbeCenter(height: h, centerWorld: cw, radius: slice.radiusMeters, inliers: slice.inlierPoints2D.count))
            }
        }

        guard probes.count >= 3 else {
            return initialStem
        }

        // Find the largest consensus subset of probe centers lying on a coherent 3D axis (slope <= 40°)
        // with mutually compatible radii (eliminates bush-polluted outlier slices!).
        var bestInliers: [ProbeCenter] = []
        var bestWeight: Double = -1.0
        let maxSlopeTan = Float(tan(40.0 * .pi / 180.0))

        for i in 0..<probes.count {
            for j in (i + 1)..<probes.count {
                let pA = probes[i], pB = probes[j]
                let dy = pB.centerWorld.y - pA.centerWorld.y
                guard abs(dy) >= 0.35 else { continue }
                let slopeX = (pB.centerWorld.x - pA.centerWorld.x) / dy
                let slopeZ = (pB.centerWorld.z - pA.centerWorld.z) / dy
                guard hypot(slopeX, slopeZ) <= maxSlopeTan else { continue }

                let refR = 0.5 * (pA.radius + pB.radius)
                let centerTol = Float(max(0.08, min(0.15, refR * 0.16)))

                var inliers: [ProbeCenter] = []
                var weight = 0.0
                for p in probes {
                    let predX = pA.centerWorld.x + slopeX * (p.centerWorld.y - pA.centerWorld.y)
                    let predZ = pA.centerWorld.z + slopeZ * (p.centerWorld.y - pA.centerWorld.y)
                    let distXZ = hypot(p.centerWorld.x - predX, p.centerWorld.z - predZ)
                    let rRatio = max(p.radius, refR) / max(0.05, min(p.radius, refR))
                    if distXZ <= centerTol && rRatio <= 1.55 {
                        inliers.append(p)
                        // Prefer tight axis alignment & clean upper-trunk slices (above low bushes)
                        let heightBonus = p.height >= 1.1 ? 1.35 : 1.0
                        let tightness = 1.0 / (1.0 + Double(distXZ) / 0.04)
                        weight += Double(p.inliers) * heightBonus * tightness
                    }
                }
                if inliers.count >= 3 && weight > bestWeight {
                    bestInliers = inliers
                    bestWeight = weight
                }
            }
        }

        guard bestInliers.count >= 3 else {
            return initialStem
        }

        let (meanCenter, rawAxis) = fit3DStemAxis(centroids: bestInliers.map(\.centerWorld))
        let tiltDeg = acos(min(1.0, max(-1.0, Double(rawAxis.y)))) * 180.0 / .pi
        // Gentle stabilization for upright trees: if detected lean is < 3.5° (within LiDAR bark noise),
        // align cleanly to gravity vertical so the measurement ring sits rock-steady and level!
        let finalAxis: SIMD3<Float> = tiltDeg < 3.5 ? SIMD3<Float>(0, 1, 0) : rawAxis

        let denom = simd_dot(finalAxis, groundNormal)
        guard abs(denom) > 0.2 else { return initialStem }
        let tGround = simd_dot(groundPoint - meanCenter, groundNormal) / denom
        let refinedBase = meanCenter + finalAxis * tGround

        // Robust median consensus radius across consensus slices
        let sortedR = bestInliers.map(\.radius).sorted()
        let consensusR = sortedR[sortedR.count / 2]

        // Tightly filter stem points around the consensus 3D trunk cylinder (strips flanking bushes!)
        let tightEnvelope = Float(consensusR + max(0.28, min(0.55, consensusR * 0.45)))
        let refinedPoints = candidates.filter { pt in
            let v = pt.position - refinedBase
            let along = simd_dot(v, finalAxis)
            guard along >= 0.20 && along <= 2.85 else { return false }
            let proj = refinedBase + finalAxis * along
            return simd_distance(pt.position, proj) <= tightEnvelope
        }

        guard refinedPoints.count >= 40 else { return initialStem }
        return SelectedStem(
            baseOnGround: refinedBase,
            axis: finalAxis,
            points: refinedPoints,
            consensusRadius: consensusR
        )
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
            guard along >= 0.20 && along <= 2.85 else { return false }
            let proj = baseOnGround + axis * along
            return simd_distance(pt.position, proj) <= min(2.85, maxStemRadius)
        }

        return SelectedStem(baseOnGround: baseOnGround, axis: axis, points: stemPoints, consensusRadius: nil)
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

    // MARK: - 2D Transverse Cross-Section Circle Fitting (RANSAC + Gauss-Newton + Anti-False-Positive Gates)

    private enum SliceFitOutcome {
        case fitted(CrossSectionSlice)
        case rejectedNonCylindrical(String)
        case insufficientPoints
    }

    private static func fitCrossSectionAt(
        height: Double,
        sliceOriginWorld: SIMD3<Float>,
        uAxis: SIMD3<Float>,
        vAxis: SIMD3<Float>,
        stemAxis: SIMD3<Float>,
        points: [MeasuredPoint],
        targetRayOrigin: SIMD3<Float>,
        cameraPositions: [SIMD3<Float>],
        rgbObservation: RGBTrunkObservation? = nil,
        expectedCenter2D: SIMD2<Double>? = nil,
        expectedRadius: Double? = nil,
        config: Config
    ) -> SliceFitOutcome {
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
        guard slicePts.count >= config.minInliersForFit else { return .insufficientPoints }
        // Deterministic spatial ordering independent of Dictionary/Set hash seeds across runs
        slicePts.sort { ($0.uv.x, $0.uv.y) < ($1.uv.x, $1.uv.y) }

        let rawCoords = slicePts.map(\.uv)

        // Project camera viewpoint(s) into the slice (u, v) plane BEFORE denoising & RANSAC so we can:
        // 1) Strip per-viewpoint LiDAR depth-bleed "comet tails" shooting straight back behind trunk edges,
        // 2) Strictly reject concave room/bush hypotheses inside RANSAC,
        // 3) Enforce the free-space optical silhouette law (circle cannot protrude into empty air!).
        func projectToSlice(_ worldPt: SIMD3<Float>) -> SIMD2<Double> {
            let rel = worldPt - sliceOriginWorld
            return SIMD2<Double>(Double(simd_dot(rel, uAxis)), Double(simd_dot(rel, vAxis)))
        }
        let targetCam2D = projectToSlice(targetRayOrigin)
        let allCams2D: [SIMD2<Double>] = cameraPositions.isEmpty
            ? [targetCam2D]
            : cameraPositions.map(projectToSlice)

        // Stage 1: Per-viewpoint angular ray comet-tail stripping (eliminates 30–95 cm depth-bleed streaks
        // behind left/right trunk edges caused by grazing dToF mixed pixels!).
        let tailStrippedPts = stripDepthBleedCometTails(
            slicePts,
            allCams2D: allCams2D,
            targetCam2D: targetCam2D,
            hasExplicitCameras: !cameraPositions.isEmpty,
            minRequired: config.minInliersForFit
        )

        // Stage 2: 2D Grid-Accelerated Radius Outlier Removal (ROR): strips sparse twigs and floating noise
        // while keeping the dense solid bark surface intact!
        let denoisedSlicePts = filterDenseSlicePoints(tailStrippedPts, minRequired: config.minInliersForFit)
        let coords = denoisedSlicePts.map(\.uv)
        let n = coords.count

        // Stage 3: Free-Space Optical Silhouette Constraint ("oba bieguny"):
        // When viewing from a compact vantage (single side / 1–2 steps, camera spread < 0.95 m) where BOTH left
        // and right trunk edges sit cleanly inside FOV with open air / distant background outside them,
        // NO valid trunk cylinder may protrude into empty sky past `[θ_min, θ_max]`!
        let camSpread: Double = {
            guard allCams2D.count >= 2 else { return 0 }
            var maxD = 0.0
            for i in 0..<allCams2D.count {
                for j in (i + 1)..<allCams2D.count {
                    maxD = max(maxD, hypot(allCams2D[i].x - allCams2D[j].x, allCams2D[i].y - allCams2D[j].y))
                }
            }
            return maxD
        }()
        let silhouetteEstimate: SilhouetteEstimate? = camSpread < 0.95
            ? estimateSilhouetteBothPolesRadius(coords: coords, camera2D: targetCam2D, config: config)
            : nil
        let hasStrictSilhouette = silhouetteEstimate?.bothEdgesOpenAir ?? false
        let hasAnyOpenEdge = silhouetteEstimate?.anyEdgeOpenAir ?? false

        // Optional real-time RGB-width + LiDAR-center-depth anchor:
        // Active across the full 0.80–2.00 m stem band on straight-on & partial-arc scans
        // when BOTH bark edges are depth-verified with strong optical contrast; gracefully yields
        // to pure 3D geometry once the user completes a walk-around!
        let activeRGB: (obs: RGBTrunkObservation, cam2D: SIMD2<Double>, center2D: SIMD2<Double>, dir2D: SIMD2<Double>, centerAngle: Double)? = {
            guard let obs = rgbObservation,
                  obs.bothEdgesDepthVerified,
                  obs.confidence >= 0.62,
                  camSpread < 1.65,
                  abs(height - 1.30) <= 0.75 else { return nil }
            let c2 = projectToSlice(obs.cameraPositionWorld)
            let ctr2 = projectToSlice(obs.estimatedCenterWorld)
            let dv = ctr2 - c2
            let len = hypot(dv.x, dv.y)
            guard len > 0.30 else { return nil }
            let dir = dv / len
            return (obs, c2, ctr2, dir, atan2(dir.y, dir.x))
        }()

        var effectiveMinR = silhouetteEstimate.map {
            max(config.minRadiusMeters, $0.tangentRadiusMeters * (hasStrictSilhouette ? 0.88 : 0.78))
        } ?? config.minRadiusMeters
        var effectiveMaxR = silhouetteEstimate.flatMap { sil -> Double? in
            if sil.bothEdgesOpenAir {
                return min(config.maxRadiusMeters, sil.tangentRadiusMeters * 1.18)
            } else if sil.anyEdgeOpenAir {
                // One side is clear open air while bushes touch the opposite flank: still cap wild inflation!
                return min(config.maxRadiusMeters, sil.tangentRadiusMeters * 1.24)
            }
            return nil
        } ?? config.maxRadiusMeters

        // Intersect with high-confidence RGB optical silhouette radius bracket when straight-on or partial-arc!
        if let rgb = activeRGB {
            let isLeadingRGB = rgb.obs.bothEdgesDepthVerified && rgb.obs.confidence >= 0.85
            let w = min(1.0, max(0.0, (rgb.obs.confidence - 0.62) / 0.33))
            let minScale = isLeadingRGB ? (0.91 + 0.02 * w) : (0.85 + 0.05 * w)
            let maxScale = isLeadingRGB ? (1.09 - 0.02 * w) : (1.18 - 0.06 * w)
            let rgbMin = max(config.minRadiusMeters, rgb.obs.estimatedRadiusMeters * minScale)
            let rgbMax = min(config.maxRadiusMeters, rgb.obs.estimatedRadiusMeters * maxScale)
            if rgbMin <= rgbMax {
                // Trust verified dual-edge RGB width cleanly even if LiDAR edges had jitter or nearby twigs!
                effectiveMinR = rgbMin
                effectiveMaxR = rgbMax
            }
        }

        @inline(__always)
        func wrapAngle(_ a: Double) -> Double {
            var d = a
            while d > .pi { d -= 2.0 * .pi }
            while d < -.pi { d += 2.0 * .pi }
            return d
        }

        // Verifies that a candidate cylinder `(c, r)` does not protrude into empty air past any open-air bark edge!
        // Evaluates LEFT and RIGHT edges independently AND enforces high-confidence RGB centerline lock!
        @inline(__always)
        func satisfiesFreeSpaceSilhouette(_ c: SIMD2<Double>, _ r: Double) -> Bool {
            if let rgb = activeRGB, rgb.obs.bothEdgesDepthVerified && rgb.obs.confidence >= 0.60 {
                let dCam = hypot(c.x - rgb.cam2D.x, c.y - rgb.cam2D.y)
                guard dCam > r * 1.04 else { return false }
                let phiC = atan2(c.y - rgb.cam2D.y, c.x - rgb.cam2D.x)
                let phiHalf = asin(min(0.99, r / dCam))
                let centerShift = abs(wrapAngle(phiC - rgb.centerAngle))
                let maxShift = max(0.016, rgb.obs.halfAngleRadians * 0.24)
                let maxHalf = rgb.obs.halfAngleRadians * 1.16 + 0.010
                let minHalf = rgb.obs.halfAngleRadians * 0.86 - 0.008
                return centerShift <= maxShift && phiHalf <= maxHalf && phiHalf >= minHalf
            }
            guard let sil = silhouetteEstimate, sil.anyEdgeOpenAir else { return true }
            let dCam = hypot(c.x - targetCam2D.x, c.y - targetCam2D.y)
            guard dCam > r * 1.04 else { return false }
            let phiCenter = atan2(c.y - targetCam2D.y, c.x - targetCam2D.x)
            let phiHalf = asin(min(0.99, r / dCam))
            let edgeSlack = max(0.015, sil.halfAngleRad * 0.20)

            // Check individual open edges independently against empty sky!
            if sil.leftEdgeOpenAir {
                let leftDiff = wrapAngle((phiCenter - phiHalf) - sil.thetaMinWorld)
                if leftDiff < -edgeSlack { return false }
            }
            if sil.rightEdgeOpenAir {
                let rightDiff = wrapAngle((phiCenter + phiHalf) - sil.thetaMaxWorld)
                if rightDiff > edgeSlack { return false }
            }

            if sil.bothEdgesOpenAir {
                let centerShift = abs(wrapAngle(phiCenter - sil.centerAngleWorld))
                let maxCenterShift = max(0.016, sil.halfAngleRad * 0.25)
                let maxHalfAngle = sil.halfAngleRad * 1.18 + 0.010
                let minHalfAngle = sil.halfAngleRad * 0.88 - 0.008
                return centerShift <= maxCenterShift && phiHalf <= maxHalfAngle && phiHalf >= minHalfAngle
            }
            return true
        }

        // Gate A (Pre-RANSAC Flat-Wall Gate): if the slice points themselves are strongly planar/linear,
        // do NOT even attempt to force a huge circle through a flat wall!
        let rawLineStats = fit2DLinePCA(coords)
        if rawLineStats.perpDepth90 < max(0.018, 0.065 * rawLineStats.chordSpan) && rawLineStats.rms < 0.030 {
            return .rejectedNonCylindrical("Plan yta / vägg (ej rund stam)")
        }

        // Subsample dense slices to at most 360 points for the RANSAC hypothesis loop (10x faster on 250k clouds!),
        // while keeping ALL `denoisedSlicePts` for final Gauss-Newton refinement and exact inlier/coverage metrics.
        let ransacItems: [(uv: SIMD2<Double>, vp: UInt16)]
        if denoisedSlicePts.count > 360 {
            let step = Double(denoisedSlicePts.count) / 360.0
            var sub: [(uv: SIMD2<Double>, vp: UInt16)] = []
            sub.reserveCapacity(360)
            var idx = 0.0
            while Int(idx) < denoisedSlicePts.count && sub.count < 360 {
                sub.append(denoisedSlicePts[Int(idx)])
                idx += step
            }
            ransacItems = sub
        } else {
            ransacItems = denoisedSlicePts
        }
        let ransacCoords = ransacItems.map(\.uv)
        let rn = ransacCoords.count
        let minRansacInliers = max(12, Int((Double(config.minInliersForFit) * Double(rn) / Double(max(1, n))).rounded(.down)))

        // Deterministic CONVEX-ONLY RANSAC 2D circle fitting
        var rng = SplitMix64(seed: 0x43495243 ^ UInt64((height * 1000).rounded()))
        var bestCenter = SIMD2<Double>(0, 0)
        var bestRadius = 0.0
        var bestScore = -1.0
        var sawOnlyConcave = false

        let iterations = min(380, max(160, rn * 2))

        // Seed high-confidence RGB-width + LiDAR-center-depth hypothesis first when straight-on!
        if let rgb = activeRGB {
            for scale in [0.96, 1.00, 1.04] {
                let rSeed = rgb.obs.estimatedRadiusMeters * scale
                guard rSeed >= effectiveMinR && rSeed <= effectiveMaxR else { continue }
                let cSeed = rgb.cam2D + rgb.dir2D * (rgb.obs.frontDepthMeters + rSeed)
                guard satisfiesFreeSpaceSilhouette(cSeed, rSeed) else { continue }
                let tol = max(0.028, min(0.055, rSeed * 0.09))
                var inlierCount = 0
                var errSum = 0.0
                for p in ransacCoords {
                    let err = abs(hypot(p.x - cSeed.x, p.y - cSeed.y) - rSeed)
                    if err <= tol {
                        inlierCount += 1
                        errSum += err
                    }
                }
                if inlierCount >= minRansacInliers {
                    let score = Double(inlierCount) - (errSum / tol) * 0.50
                    if score > bestScore {
                        bestScore = score
                        bestCenter = cSeed
                        bestRadius = rSeed
                    }
                }
            }
        }

        // Seed exact optical silhouette cylinder hypothesis (plus small radius perturbations) BEFORE random triplets
        // so straight-on scans of Ø 30–100 cm trees always evaluate the dead-center optical silhouette fit!
        if let sil = silhouetteEstimate, hasAnyOpenEdge {
            let dirX = cos(sil.centerAngleWorld)
            let dirY = sin(sil.centerAngleWorld)
            for scale in [0.98, 1.04, 1.10] {
                let rSeed = sil.tangentRadiusMeters * scale
                guard rSeed >= effectiveMinR && rSeed <= effectiveMaxR else { continue }
                let cSeed = SIMD2<Double>(
                    targetCam2D.x + (sil.frontDistMeters + rSeed) * dirX,
                    targetCam2D.y + (sil.frontDistMeters + rSeed) * dirY
                )
                guard satisfiesFreeSpaceSilhouette(cSeed, rSeed) else { continue }
                let tol = max(0.025, min(0.050, rSeed * 0.08))
                var inlierCount = 0
                var errSum = 0.0
                for p in ransacCoords {
                    let err = abs(hypot(p.x - cSeed.x, p.y - cSeed.y) - rSeed)
                    if err <= tol {
                        inlierCount += 1
                        errSum += err
                    }
                }
                if inlierCount >= minRansacInliers {
                    let score = Double(inlierCount) - (errSum / tol) * 0.55
                    if score > bestScore {
                        bestScore = score
                        bestCenter = cSeed
                        bestRadius = rSeed
                    }
                }
            }
        }

        for _ in 0..<iterations {
            let i0 = Int(rng.next() % UInt64(rn))
            let i1 = Int(rng.next() % UInt64(rn))
            let i2 = Int(rng.next() % UInt64(rn))
            guard i0 != i1, i1 != i2, i0 != i2 else { continue }

            guard let (c, r) = circumcircle(ransacCoords[i0], ransacCoords[i1], ransacCoords[i2]),
                  r >= config.minRadiusMeters, r <= config.maxRadiusMeters else { continue }

            // Enforce silhouette tangent-ray & free-space optical bounds:
            // Circle can NEVER balloon or shift sideways into empty sky past the visible bark edges!
            guard r >= effectiveMinR && r <= effectiveMaxR else { continue }
            guard satisfiesFreeSpaceSilhouette(c, r) else { continue }

            // If we already have a consensus stem axis from Pass 1, keep candidate circles anchored to this stem!
            if let expC = expectedCenter2D, let expR = expectedRadius {
                let cShift = hypot(c.x - expC.x, c.y - expC.y)
                let maxShift = max(0.24, expR * 0.45)
                let rRatio = max(r, expR) / max(0.05, min(r, expR))
                guard cShift <= maxShift && rRatio <= 1.55 else { continue }
            }

            // CRITICAL: Enforce camera-outside AND convexity INSIDE RANSAC so flanking bushes in front of a trunk
            // can NEVER hijack RANSAC into fitting a giant concave circle that then gets rejected!
            let camInside = allCams2D.contains { cam in
                hypot(cam.x - c.x, cam.y - c.y) < r * 0.85
            }
            if camInside {
                sawOnlyConcave = true
                continue
            }

            let sampleIdxs = [i0, i1, i2]
            if !cameraPositions.isEmpty {
                var dotSum = 0.0
                for idx in sampleIdxs {
                    let pt = ransacItems[idx].uv
                    let vp = Int(ransacItems[idx].vp)
                    let cam2D = vp < allCams2D.count ? allCams2D[vp] : targetCam2D
                    let rx = (pt.x - c.x) / r
                    let ry = (pt.y - c.y) / r
                    let tcx = cam2D.x - pt.x
                    let tcy = cam2D.y - pt.y
                    let cl = hypot(tcx, tcy)
                    if cl > 1e-4 { dotSum += (rx * tcx + ry * tcy) / cl }
                }
                if (dotSum / 3.0) < 0.05 {
                    sawOnlyConcave = true
                    continue
                }
            } else {
                // Single-camera fallback: reject clearly concave triplet facing away from camera
                var dotSum = 0.0
                var meanDist = 0.0
                for idx in sampleIdxs {
                    let pt = ransacCoords[idx]
                    let rx = (pt.x - c.x) / r
                    let ry = (pt.y - c.y) / r
                    let tcx = targetCam2D.x - pt.x
                    let tcy = targetCam2D.y - pt.y
                    let cl = hypot(tcx, tcy)
                    meanDist += cl
                    if cl > 1e-4 { dotSum += (rx * tcx + ry * tcy) / cl }
                }
                let centerDist = hypot(targetCam2D.x - c.x, targetCam2D.y - c.y)
                if (dotSum / 3.0) < -0.25 && centerDist < (meanDist / 3.0) - r * 0.15 {
                    sawOnlyConcave = true
                    continue
                }
            }

            // Tight radial tolerance (2.2–4.5 cm) so bark fits crisply without absorbing twigs outside the outline!
            let tol = max(0.022, min(0.045, r * 0.06))
            var inlierCount = 0
            var errSum = 0.0
            for p in ransacCoords {
                let err = abs(hypot(p.x - c.x, p.y - c.y) - r)
                if err <= tol {
                    inlierCount += 1
                    errSum += err
                }
            }
            guard inlierCount >= minRansacInliers else { continue }
            // Favor tight radial residuals over loose huge circles
            let score = Double(inlierCount) - (errSum / tol) * 0.55
            if score > bestScore {
                bestScore = score
                bestCenter = c
                bestRadius = r
            }
        }

        guard bestRadius > 0 else {
            return .rejectedNonCylindrical(sawOnlyConcave ? "Konkav omgivning / rum (ej utåtbuktad stam)" : "Ingen cirkulär stamform")
        }

        // Collect inliers & refine via geometric Gauss-Newton least-squares!
        let initialTol = max(0.030, min(0.065, bestRadius * 0.085))
        let inliers = coords.filter { abs(hypot($0.x - bestCenter.x, $0.y - bestCenter.y) - bestRadius) <= initialTol }
        guard inliers.count >= config.minInliersForFit else { return .rejectedNonCylindrical("För få inliers för stam") }

        let (gnCenter, gnRadius) = refineCircleGaussNewton(
            points: inliers,
            initialCenter: bestCenter,
            initialRadius: bestRadius,
            minRadius: effectiveMinR,
            maxRadius: effectiveMaxR
        )
        // If Gauss-Newton drifted sideways outside the open-air silhouette corridor due to depth-slab noise,
        // keep the free-space-verified RANSAC/silhouette circle so the ring never sticks into empty sky!
        var (refinedCenter, refinedRadius): (SIMD2<Double>, Double) = satisfiesFreeSpaceSilhouette(gnCenter, gnRadius)
            ? (gnCenter, gnRadius)
            : (bestCenter, bestRadius)

        // Smooth RGB+LiDAR fusion on straight-on single-vantage scans:
        // When angular coverage is still partial (< 150°) and RGB optical silhouette is strong & verified on both edges,
        // anchor radius & centerline smoothly toward R_rgb; once the user walks around (>= 150°, >= 3 viewpoints),
        // hand 100% priority to pure 3D point-cloud geometry!
        if let rgb = activeRGB, rgb.obs.bothEdgesDepthVerified && rgb.obs.confidence >= 0.55 {
            // Quick preliminary coverage check on inliers to determine straight-on vs walk-around blend weight
            var prelimBins = Set<Int>()
            var prelimVPs = Set<UInt16>()
            let prelimTol = max(0.035, min(0.075, refinedRadius * 0.095))
            for item in tailStrippedPts {
                if abs(hypot(item.uv.x - refinedCenter.x, item.uv.y - refinedCenter.y) - refinedRadius) <= prelimTol {
                    var a = atan2(item.uv.y - refinedCenter.y, item.uv.x - refinedCenter.x)
                    if a < 0 { a += 2.0 * .pi }
                    prelimBins.insert(Int(a / ((2.0 * .pi) / 72.0)))
                    prelimVPs.insert(item.vp)
                }
            }
            let prelimCovDeg = Double(prelimBins.count) * 5.0
            let isWalkAroundComplete = prelimCovDeg >= 190.0 && prelimVPs.count >= 4
            if !isWalkAroundComplete {
                // Field-calibrated leading role for high-confidence dual-edge RGB (c >= 0.85):
                // optical bark width + raw center LiDAR depth routinely achieves ±0.5–2.5 cm accuracy
                // on straight-on & 1-step scans (< 145°), so let it lead (up to ~90% weight) while
                // smoothly fading to 0% across 145° -> 190° when walking around the full trunk!
                let isLeadingRGB = rgb.obs.confidence >= 0.85
                let covFade: Double
                let maxWeight: Double
                if isLeadingRGB {
                    covFade = prelimCovDeg <= 145.0 ? 1.0 : min(1.0, max(0.0, (190.0 - prelimCovDeg) / 45.0))
                    maxWeight = 0.92
                } else {
                    covFade = min(1.0, max(0.0, (175.0 - prelimCovDeg) / 55.0))
                    maxWeight = 0.68
                }
                let wRGB = maxWeight * rgb.obs.confidence * covFade
                let blendedR = refinedRadius * (1.0 - wRGB) + rgb.obs.estimatedRadiusMeters * wRGB
                let rgbAlignedCenter = rgb.cam2D + rgb.dir2D * (rgb.obs.frontDepthMeters + blendedR)
                refinedRadius = blendedR
                refinedCenter = refinedCenter * (1.0 - wRGB) + rgbAlignedCenter * wRGB
            }
        }

        // Final inlier/outlier partition (evaluated on comet-tail-stripped points so tails don't inflate RMS/coverage!)
        let finalTol = max(0.032, min(0.075, refinedRadius * 0.095))
        var finalInliers: [SIMD2<Double>] = []
        var finalInlierItems: [(uv: SIMD2<Double>, vp: UInt16)] = []
        var finalOutliers: [SIMD2<Double>] = []
        var sliceViewpoints = Set<UInt16>()
        var sqErrSum = 0.0

        for item in tailStrippedPts {
            let err = abs(hypot(item.uv.x - refinedCenter.x, item.uv.y - refinedCenter.y) - refinedRadius)
            if err <= finalTol {
                finalInliers.append(item.uv)
                finalInlierItems.append(item)
                sliceViewpoints.insert(item.vp)
                sqErrSum += err * err
            } else {
                finalOutliers.append(item.uv)
            }
        }
        guard finalInliers.count >= config.minInliersForFit else { return .rejectedNonCylindrical("För få inliers för stam") }
        _ = rawCoords

        let rms = sqrt(sqErrSum / Double(finalInliers.count))

        // Gate B (Post-Refinement Planarity / Flat-Wall Gate):
        // A genuine curved trunk MUST beat a straight line by a clear margin AND exhibit genuine curvature sagitta!
        // For narrow straight-on trunks (<= 85 cm chord) with verified open air on BOTH left & right edges,
        // allow slightly tighter line-vs-circle gain since a thin Ø 35–45 cm trunk's sagitta is only 4–6 cm against ~2 cm LiDAR noise.
        let inlierLineStats = fit2DLinePCA(finalInliers)
        let isVerifiedFreeStandingTrunk = (hasStrictSilhouette || (activeRGB?.obs.bothEdgesDepthVerified == true && (activeRGB?.obs.confidence ?? 0) >= 0.58)) && inlierLineStats.chordSpan <= 0.85
        let minLineGain = isVerifiedFreeStandingTrunk ? 1.12 : 1.40
        let minLineRmsFloor = isVerifiedFreeStandingTrunk ? 0.011 : 0.014
        if inlierLineStats.perpDepth90 < max(0.018, 0.070 * inlierLineStats.chordSpan)
            || inlierLineStats.rms <= max(minLineRmsFloor, rms * minLineGain) {
            return .rejectedNonCylindrical("Plan yta / vägg (rak profil)")
        }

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

        // Gate C (Post-Refinement Convexity-Toward-Camera Verification):
        // 1. Camera MUST be outside the refined tree cylinder.
        let anyCameraInsideCircle = allCams2D.contains { cam in
            hypot(cam.x - refinedCenter.x, cam.y - refinedCenter.y) < refinedRadius * 0.85
        }
        if anyCameraInsideCircle {
            return .rejectedNonCylindrical("Konkav omgivning / rum (kameran inuti cirkeln)")
        }

        // 2. Surface convexity check: on a real tree trunk, the outward radial vector (pt - center) points TOWARD
        //    the camera that measured it; inside a concave room corner it points AWAY (dot strongly negative!).
        if !cameraPositions.isEmpty {
            var dotSum = 0.0
            var dotCount = 0
            for item in finalInlierItems {
                let idx = Int(item.vp)
                let cam2D = idx < allCams2D.count ? allCams2D[idx] : targetCam2D
                let radial = item.uv - refinedCenter
                let toCam = cam2D - item.uv
                let rLen = hypot(radial.x, radial.y)
                let cLen = hypot(toCam.x, toCam.y)
                guard rLen > 1e-5, cLen > 1e-5 else { continue }
                dotSum += (radial.x * toCam.x + radial.y * toCam.y) / (rLen * cLen)
                dotCount += 1
            }
            if dotCount > 0 && (dotSum / Double(dotCount)) < 0.08 {
                return .rejectedNonCylindrical("Konkav yta / innerhörn (ej utåtbuktad stam)")
            }
        } else if angularCoverageDeg < 220.0 {
            // Single-viewpoint fallback (e.g. unit tests without per-viewpoint camera array):
            // Concave room corners have strongly negative radial-to-camera dot product (< -0.25) AND
            // fitted circle center closer to camera than the measured points themselves!
            var dotSum = 0.0
            var meanPtDistToCam = 0.0
            for p in finalInliers {
                let radial = p - refinedCenter
                let toCam = targetCam2D - p
                let rLen = hypot(radial.x, radial.y)
                let cLen = hypot(toCam.x, toCam.y)
                if rLen > 1e-5 && cLen > 1e-5 {
                    dotSum += (radial.x * toCam.x + radial.y * toCam.y) / (rLen * cLen)
                }
                meanPtDistToCam += cLen
            }
            let meanDot = dotSum / Double(finalInliers.count)
            meanPtDistToCam /= Double(finalInliers.count)
            let centerDistToCam = hypot(targetCam2D.x - refinedCenter.x, targetCam2D.y - refinedCenter.y)
            if meanDot < -0.25 || (meanDot < -0.10 && centerDistToCam < meanPtDistToCam - refinedRadius * 0.15) {
                return .rejectedNonCylindrical("Konkav yta / innerhörn (ej utåtbuktad stam)")
            }
        }

        // Gate D (Sharp Piecewise-Linear 90° Corner Gate — eliminates exterior building corners & square columns!):
        // Check BOTH the fitted inliers AND the raw slice cloud so RANSAC cannot tuck a circle inside a 90° corner.
        if angularCoverageDeg < 245.0 && rms > 0.003 {
            if isSharpPiecewiseLinearCorner(finalInliers, lineStats: inlierLineStats, circleRMS: rms) {
                return .rejectedNonCylindrical("Skarpt hörn / kantig yta (ej rund stam)")
            }
        }
        if Double(finalInliers.count) / Double(max(1, coords.count)) < 0.85 {
            if isSharpPiecewiseLinearCorner(coords, lineStats: rawLineStats, circleRMS: max(rms, 0.020)) {
                return .rejectedNonCylindrical("Skarpt hörn / kantig yta (ej rund stam)")
            }
        }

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
        let isIrregular = (rms > 0.019 && irregularityRatio > 0.038) || rms > 0.036

        return .fitted(CrossSectionSlice(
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
            lineFitRMSMeters: inlierLineStats.rms,
            observedArcPerimeterMeters: observedArcPerimeter,
            isIrregularCrossSection: isIrregular,
            independentViewpointsInSlice: sliceViewpoints.count,
            hasBothSilhouettePoles: hasStrictSilhouette || (activeRGB?.obs.bothEdgesDepthVerified == true && (activeRGB?.obs.confidence ?? 0) >= 0.55)
        ))
    }

    // MARK: - Global Multi-Height Stem Taper Fit (0.80–2.00 m Huber-IRLS) & Exact Slice Reconstruction

    private struct MultiHeightTaperResult {
        let radiusAtTarget: Double
        let taperSlopePerMeter: Double
        let centerAtTarget2D: SIMD2<Double>
        let madMeters: Double
        let cleanCount: Int
        let heightSpanMeters: Double
    }

    /// Fits a robust Huber-IRLS linear stem taper model `R(h) = R_target + slope * (h - targetHeight)`
    /// across coherent cross-sections in `0.80–2.00 m`, automatically rejecting individual height slices
    /// distorted by bushes, knots, or partial occlusions!
    private static func fitRobustMultiHeightTaper(
        slices: [(height: Double, slice: CrossSectionSlice)],
        targetHeight: Double,
        config: Config
    ) -> MultiHeightTaperResult? {
        guard slices.count >= 2 else { return nil }
        let sortedR = slices.map(\.slice.radiusMeters).sorted()
        let rMed = sortedR[sortedR.count / 2]
        let absDevs = sortedR.map { abs($0 - rMed) }.sorted()
        let mad = max(0.008, absDevs[absDevs.count / 2])

        // Reject outlier heights (e.g. a dense bush/branch right at 1.30 m inflating a single slice!)
        let outlierCut = max(0.045, 2.8 * mad)
        let clean = slices.filter { abs($0.slice.radiusMeters - rMed) <= outlierCut }
        let pool = clean.count >= 2 ? clean : slices

        let minH = pool.map(\.height).min() ?? targetHeight
        let maxH = pool.map(\.height).max() ?? targetHeight
        let hSpan = maxH - minH

        // Base quality weights: favor higher coverage, more inliers, and lower radial RMS
        let baseWeights: [Double] = pool.map { item in
            let s = item.slice
            return Double(max(20, s.inlierPoints2D.count))
                * max(0.35, s.angularCoverageDegrees / 180.0)
                / max(0.012, s.residualRMSMeters)
        }

        var rTarget = rMed
        var slope = 0.0
        let huberDelta = 0.015

        // 5-iteration Huber-IRLS linear taper regression (clamped to physically plausible dendrometric taper)
        if pool.count >= 3 && hSpan >= 0.40 {
            for _ in 0..<5 {
                var sw = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0
                for i in 0..<pool.count {
                    let x = pool[i].height - targetHeight
                    let y = pool[i].slice.radiusMeters
                    let res = abs(y - (rTarget + slope * x))
                    let huberW = res <= huberDelta ? 1.0 : (huberDelta / res)
                    let w = baseWeights[i] * huberW
                    sw += w
                    sx += w * x
                    sy += w * y
                    sxx += w * x * x
                    sxy += w * x * y
                }
                let denom = sw * sxx - sx * sx
                guard sw > 1e-6 else { break }
                if abs(denom) > 1e-8 {
                    let rawSlope = (sw * sxy - sx * sy) / denom
                    // Natural stem taper above root flare (0.8–2.0 m): gentle upward taper up to -4.5 cm/m;
                    // allow at most +1.2 cm/m minor bark flare so noise never creates absurd upward expansion.
                    slope = max(-0.045, min(0.012, rawSlope))
                    rTarget = (sy - slope * sx) / sw
                } else {
                    rTarget = sy / sw
                    slope = 0.0
                }
            }
        } else {
            // Too narrow a vertical span for reliable slope -> weighted Huber average radius
            for _ in 0..<3 {
                var sw = 0.0, sy = 0.0
                for i in 0..<pool.count {
                    let y = pool[i].slice.radiusMeters
                    let res = abs(y - rTarget)
                    let huberW = res <= huberDelta ? 1.0 : (huberDelta / res)
                    let w = baseWeights[i] * huberW
                    sw += w
                    sy += w * y
                }
                if sw > 1e-6 { rTarget = sy / sw }
            }
        }

        // Weighted median/mean 2D center at targetHeight across clean heights
        var cSum = SIMD2<Double>(0, 0)
        var cwSum = 0.0
        for i in 0..<pool.count {
            let w = baseWeights[i]
            cSum += pool[i].slice.center2D * w
            cwSum += w
        }
        let center2D = cwSum > 1e-6 ? (cSum / cwSum) : .zero
        let clampedR = max(config.minRadiusMeters, min(config.maxRadiusMeters, rTarget))
        _ = baseWeights

        return MultiHeightTaperResult(
            radiusAtTarget: clampedR,
            taperSlopePerMeter: slope,
            centerAtTarget2D: center2D,
            madMeters: mad,
            cleanCount: pool.count,
            heightSpanMeters: hSpan
        )
    }

    /// Rebuilds a strictly self-consistent `CrossSectionSlice` at `height` using the globally robust
    /// `(center2D, radiusMeters)` and re-partitioning the actual measured LiDAR points at `height ± 5 cm`
    /// so 2D cross-section, 3D cylinder, and numeric DBH stay 100% identical.
    private static func rebuildSliceAtHeight(
        height: Double,
        sliceOriginWorld: SIMD3<Float>,
        uAxis: SIMD3<Float>,
        vAxis: SIMD3<Float>,
        stemAxis: SIMD3<Float>,
        center2D: SIMD2<Double>,
        radiusMeters: Double,
        points: [MeasuredPoint],
        fallbackReferenceSlice: CrossSectionSlice,
        config: Config
    ) -> CrossSectionSlice {
        let halfThick = Float(config.sliceHalfThicknessMeters)
        let tol = max(0.035, min(0.075, radiusMeters * 0.10))
        var inliers: [SIMD2<Double>] = []
        var outliers: [SIMD2<Double>] = []
        var vps = Set<UInt16>()
        var sqErrSum = 0.0

        for p in points {
            let rel = p.position - sliceOriginWorld
            guard abs(simd_dot(rel, stemAxis)) <= halfThick else { continue }
            let uv = SIMD2<Double>(Double(simd_dot(rel, uAxis)), Double(simd_dot(rel, vAxis)))
            let err = abs(hypot(uv.x - center2D.x, uv.y - center2D.y) - radiusMeters)
            if err <= tol {
                inliers.append(uv)
                vps.insert(p.viewpointIndex)
                sqErrSum += err * err
            } else {
                outliers.append(uv)
            }
        }

        // If `1.30 m` had enough direct bark points around the global cylinder, compute exact arcs & RMS directly;
        // if `1.30 m` was heavily occluded by a dense bush, keep the honest measured points + inherit reliable
        // coverage/RMS metrics from the clean supporting slices so 2D view shows bush outliers transparently!
        if inliers.count >= config.minInliersForFit {
            let rms = sqrt(sqErrSum / Double(inliers.count))
            let binCount = 72
            let binWidth = (2.0 * .pi) / Double(binCount)
            var occupied = Array(repeating: false, count: binCount)
            var binPoints: [[SIMD2<Double>]] = Array(repeating: [], count: binCount)
            for p in inliers {
                var a = atan2(p.y - center2D.y, p.x - center2D.x)
                if a < 0 { a += 2.0 * .pi }
                let b = min(binCount - 1, max(0, Int(a / binWidth)))
                occupied[b] = true
                binPoints[b].append(p)
            }
            var smoothed = occupied
            for i in 0..<binCount where !occupied[i] {
                if occupied[(i - 1 + binCount) % binCount] && occupied[(i + 1) % binCount] {
                    smoothed[i] = true
                }
            }
            let covDeg = Double(smoothed.filter { $0 }.count) * 5.0
            let (measuredArcs, inferredArcs) = extractArcIntervals(occupied: smoothed, binWidth: binWidth)

            var arcPerim = 0.0
            var prevMean: SIMD2<Double>?
            var prevIdx: Int?
            for i in 0..<binCount where !binPoints[i].isEmpty {
                var sum = SIMD2<Double>(0, 0)
                for p in binPoints[i] { sum += p }
                let m = sum / Double(binPoints[i].count)
                if let pm = prevMean, let pi = prevIdx, (i - pi) <= 2 {
                    arcPerim += hypot(m.x - pm.x, m.y - pm.y)
                }
                prevMean = m
                prevIdx = i
            }

            let lineStats = fit2DLinePCA(inliers)
            let irregRatio = rms / max(0.05, radiusMeters)
            let isIrreg = (rms > 0.019 && irregRatio > 0.038) || rms > 0.036

            return CrossSectionSlice(
                measurementHeightMeters: height,
                sliceThicknessMeters: config.sliceHalfThicknessMeters * 2.0,
                sliceOriginWorld: sliceOriginWorld,
                uAxisWorld: uAxis,
                vAxisWorld: vAxis,
                stemAxisWorld: stemAxis,
                center2D: center2D,
                radiusMeters: radiusMeters,
                inlierPoints2D: inliers,
                outlierPoints2D: outliers,
                measuredArcs: measuredArcs,
                inferredArcs: inferredArcs,
                angularCoverageDegrees: max(covDeg, fallbackReferenceSlice.angularCoverageDegrees * 0.85),
                residualRMSMeters: rms,
                lineFitRMSMeters: lineStats.rms,
                observedArcPerimeterMeters: arcPerim,
                isIrregularCrossSection: isIrreg,
                independentViewpointsInSlice: max(vps.count, fallbackReferenceSlice.independentViewpointsInSlice),
                hasBothSilhouettePoles: fallbackReferenceSlice.hasBothSilhouettePoles
            )
        } else {
            return CrossSectionSlice(
                measurementHeightMeters: height,
                sliceThicknessMeters: config.sliceHalfThicknessMeters * 2.0,
                sliceOriginWorld: sliceOriginWorld,
                uAxisWorld: uAxis,
                vAxisWorld: vAxis,
                stemAxisWorld: stemAxis,
                center2D: center2D,
                radiusMeters: radiusMeters,
                inlierPoints2D: inliers,
                outlierPoints2D: outliers,
                measuredArcs: fallbackReferenceSlice.measuredArcs,
                inferredArcs: fallbackReferenceSlice.inferredArcs,
                angularCoverageDegrees: fallbackReferenceSlice.angularCoverageDegrees,
                residualRMSMeters: max(fallbackReferenceSlice.residualRMSMeters, 0.018),
                lineFitRMSMeters: fallbackReferenceSlice.lineFitRMSMeters,
                observedArcPerimeterMeters: fallbackReferenceSlice.observedArcPerimeterMeters,
                isIrregularCrossSection: fallbackReferenceSlice.isIrregularCrossSection,
                independentViewpointsInSlice: fallbackReferenceSlice.independentViewpointsInSlice,
                hasBothSilhouettePoles: fallbackReferenceSlice.hasBothSilhouettePoles
            )
        }
    }

    // MARK: - Per-Viewpoint Ray Comet-Tail Stripping, 2D ROR & Free-Space Optical Silhouette

    /// Strips LiDAR mixed-pixel / grazing-angle depth-bleed "comet tails" streaming straight backward
    /// along camera rays behind trunk silhouette edges (observed up to 40–95 cm deep in real iPhone 16 Pro scans!).
    /// Because a solid opaque tree trunk has only ONE visible bark surface per camera ray from any single viewpoint,
    /// points trailing continuously > 10 cm behind the leading bark surface in the same 0.5° ray are physical artifacts.
    private static func stripDepthBleedCometTails(
        _ slicePts: [(uv: SIMD2<Double>, vp: UInt16)],
        allCams2D: [SIMD2<Double>],
        targetCam2D: SIMD2<Double>,
        hasExplicitCameras: Bool,
        minRequired: Int
    ) -> [(uv: SIMD2<Double>, vp: UInt16)] {
        guard slicePts.count >= max(40, minRequired * 2) else { return slicePts }

        // Group by viewpoint so multi-viewpoint wrap-around points are evaluated against their OWN camera!
        var byVP: [UInt16: [(uv: SIMD2<Double>, vp: UInt16)]] = [:]
        for item in slicePts {
            byVP[item.vp, default: []].append(item)
        }
        // If multiple viewpoints exist WITHOUT explicit camera positions (e.g. legacy 360° synthetic test),
        // we don't know where each viewpoint stood — skip ray-tail stripping rather than clipping the far side!
        guard hasExplicitCameras || byVP.count == 1 else { return slicePts }

        var kept: [(uv: SIMD2<Double>, vp: UInt16)] = []
        kept.reserveCapacity(slicePts.count)

        let binScale = 720.0 / (2.0 * .pi) // 0.5° angular ray bins

        for (vp, items) in byVP {
            guard items.count >= 20 else {
                kept.append(contentsOf: items)
                continue
            }
            let vpIdx = Int(vp)
            let cam = (hasExplicitCameras && vpIdx < allCams2D.count) ? allCams2D[vpIdx] : targetCam2D

            var rays: [Int: [(item: (uv: SIMD2<Double>, vp: UInt16), dist: Double)]] = [:]
            rays.reserveCapacity(items.count / 2)
            for item in items {
                let dx = item.uv.x - cam.x
                let dy = item.uv.y - cam.y
                let d = hypot(dx, dy)
                var ang = atan2(dy, dx)
                if ang < 0 { ang += 2.0 * .pi }
                let b = Int(floor(ang * binScale))
                rays[b, default: []].append((item, d))
            }

            for (_, rayPts) in rays {
                guard rayPts.count >= 4 else {
                    for entry in rayPts { kept.append(entry.item) }
                    continue
                }
                let sorted = rayPts.sorted { $0.dist < $1.dist }
                let raySpread = sorted.last!.dist - sorted.first!.dist
                // Clean bark surface without a depth-bleed tail (<= 16 cm radial spread): keep intact!
                guard raySpread > 0.16 else {
                    for entry in sorted { kept.append(entry.item) }
                    continue
                }
                // Leading bark depth = ~10th percentile (skips 1–2 lone foreground twigs while staying strictly
                // on the front bark even when an edge ray contains a heavy comet tail behind it!)
                let leadIdx = min(2, sorted.count / 10)
                let dLead = sorted[leadIdx].dist
                let maxBarkDepth = dLead + 0.10

                if hasExplicitCameras {
                    // Single viewpoint seeing an opaque trunk: keep only the front bark shell along this ray!
                    for entry in sorted where entry.dist <= maxBarkDepth {
                        kept.append(entry.item)
                    }
                } else {
                    // Legacy single-camera fallback (e.g. replaying 360° .las without viewpoint tags):
                    // Strip contiguous comet tails (extending > 10 cm behind dLead), while keeping a genuinely
                    // separate far-side bark shell separated by a hollow > 0.18 m interior gap!
                    var prevDist = sorted[0].dist
                    var inCometTail = false
                    for entry in sorted {
                        let gap = entry.dist - prevDist
                        if entry.dist <= maxBarkDepth {
                            kept.append(entry.item)
                            inCometTail = false
                        } else if gap > 0.18 {
                            kept.append(entry.item)
                            inCometTail = false
                        } else if !inCometTail {
                            inCometTail = true
                        }
                        prevDist = entry.dist
                    }
                }
            }
        }

        return kept.count >= minRequired ? kept : slicePts
    }

    /// O(N) 2D grid-accelerated Radius Outlier Removal (4 cm cells, 3x3 neighborhood = ±6 cm).
    /// Eliminates sparse floating twigs, leafless branches, and LiDAR edge-bleed pixels while
    /// keeping the dense solid bark surface untouched.
    private static func filterDenseSlicePoints(
        _ slicePts: [(uv: SIMD2<Double>, vp: UInt16)],
        minRequired: Int
    ) -> [(uv: SIMD2<Double>, vp: UInt16)] {
        guard slicePts.count >= max(45, minRequired * 2) else { return slicePts }
        struct Cell2D: Hashable { let x: Int32; let y: Int32 }
        let invCell = 1.0 / 0.04
        var counts: [Cell2D: Int] = [:]
        counts.reserveCapacity(slicePts.count / 2)
        var keys: [Cell2D] = []
        keys.reserveCapacity(slicePts.count)

        for item in slicePts {
            let k = Cell2D(x: Int32(floor(item.uv.x * invCell)), y: Int32(floor(item.uv.y * invCell)))
            keys.append(k)
            counts[k, default: 0] += 1
        }

        var densities: [Int] = []
        densities.reserveCapacity(slicePts.count)
        for k in keys {
            var sum = 0
            for dx: Int32 in -1...1 {
                for dy: Int32 in -1...1 {
                    if let c = counts[Cell2D(x: k.x + dx, y: k.y + dy)] {
                        sum += c
                    }
                }
            }
            densities.append(sum)
        }

        let sortedDens = densities.sorted()
        let median = sortedDens[sortedDens.count / 2]
        // Strip sparse bushes, twigs, and floating edge pixels (< 28% of median bark density);
        // with uniform stride-2 capture up to 4.5 m, real curved trunk flanks stay well above this floor!
        guard median >= 10 else { return slicePts }
        let threshold = max(4, Int(Double(median) * 0.28))

        var filtered: [(uv: SIMD2<Double>, vp: UInt16)] = []
        filtered.reserveCapacity(slicePts.count)
        for i in 0..<slicePts.count where densities[i] >= threshold {
            filtered.append(slicePts[i])
        }
        return filtered.count >= minRequired ? filtered : slicePts
    }

    private struct SilhouetteEstimate {
        let centerAngleWorld: Double
        let thetaMinWorld: Double
        let thetaMaxWorld: Double
        let halfAngleRad: Double
        let frontDistMeters: Double
        let tangentRadiusMeters: Double
        let leftEdgeOpenAir: Bool
        let rightEdgeOpenAir: Bool
        var bothEdgesOpenAir: Bool { leftEdgeOpenAir && rightEdgeOpenAir }
        var anyEdgeOpenAir: Bool { leftEdgeOpenAir || rightEdgeOpenAir }
    }

    /// Computes an exact tangent-ray optical silhouette estimate `R = d_front * sin(α) / (1 - sin(α))`
    /// from the comet-tail-stripped foreground trunk cluster and checks whether BOTH left & right
    /// silhouette edges are bounded by open air / distant background (zero foreground obstacles in the
    /// adjacent 1°–5° outer margin).
    private static func estimateSilhouetteBothPolesRadius(
        coords: [SIMD2<Double>],
        camera2D: SIMD2<Double>,
        config: Config
    ) -> SilhouetteEstimate? {
        guard coords.count >= 25 else { return nil }

        // Circular mean direction from camera to slice points (handles ±π wraparound cleanly)
        var sinSum = 0.0, cosSum = 0.0
        var rawPolar: [(ang: Double, dist: Double)] = []
        rawPolar.reserveCapacity(coords.count)
        for p in coords {
            let dx = p.x - camera2D.x
            let dy = p.y - camera2D.y
            let d = hypot(dx, dy)
            guard d >= 0.40 else { continue }
            let a = atan2(dy, dx)
            sinSum += sin(a)
            cosSum += cos(a)
            rawPolar.append((a, d))
        }
        guard rawPolar.count >= 25 else { return nil }
        let meanAngle = atan2(sinSum, cosSum)

        // Unwrap relative angles around meanAngle
        let relPolar: [(relAng: Double, dist: Double)] = rawPolar.map { item in
            var diff = item.ang - meanAngle
            while diff > .pi { diff -= 2.0 * .pi }
            while diff < -.pi { diff += 2.0 * .pi }
            return (diff, item.dist)
        }

        let sortedDists = relPolar.map(\.dist).sorted()
        let dFront = sortedDists[max(0, Int(Double(sortedDists.count) * 0.05))]

        // Isolate foreground trunk depth band (excludes distant background trees/walls behind the trunk)
        let trunkDepthBand = relPolar.filter { $0.dist <= dFront + 0.90 }
        guard trunkDepthBand.count >= 25 else { return nil }

        // Keep only the largest contiguous, dense angular cluster (bin = 1.5°):
        // On dense real LiDAR slices (peak >= 25 pts/bin), ignore sparse bush fringe bins (< 18% of peak)
        // and split on sharp front-surface depth cliffs (> 0.35 m) so adjacent bushes don't widen the trunk silhouette!
        let binDeg = 1.5
        let binRad = binDeg * .pi / 180.0
        var angBins: [Int: [(relAng: Double, dist: Double)]] = [:]
        for p in trunkDepthBand {
            let b = Int(floor(p.relAng / binRad))
            angBins[b, default: []].append(p)
        }
        let peakBinCount = angBins.values.map(\.count).max() ?? 0
        let minBinCount = (coords.count >= 400 && peakBinCount >= 40) ? max(4, Int(Double(peakBinCount) * 0.18)) : 1
        var binLeadDist: [Int: Double] = [:]
        var denseBins: [Int] = []
        for (b, pts) in angBins where pts.count >= minBinCount {
            let ds = pts.map(\.dist).sorted()
            binLeadDist[b] = ds[ds.count / 5] // leading front bark depth (safe on 360° & steep flanks!)
            denseBins.append(b)
        }
        denseBins.sort()
        guard !denseBins.isEmpty else { return nil }

        var clusters: [[Int]] = []
        var cur: [Int] = [denseBins[0]]
        for b in denseBins.dropFirst() {
            let prevB = cur.last!
            let angGap = b - prevB
            let depthStep = abs((binLeadDist[b] ?? 0) - (binLeadDist[prevB] ?? 0))
            if angGap <= 2 && depthStep <= 0.35 {
                cur.append(b)
            } else {
                clusters.append(cur)
                cur = [b]
            }
        }
        clusters.append(cur)

        guard let mainCluster = clusters.max(by: { c1, c2 in
            let n1 = c1.reduce(0) { $0 + (angBins[$1]?.count ?? 0) }
            let n2 = c2.reduce(0) { $0 + (angBins[$1]?.count ?? 0) }
            return n1 < n2
        }) else { return nil }

        let mainPts = mainCluster.flatMap { angBins[$0] ?? [] }
        guard mainPts.count >= 25 else { return nil }

        let sortedAngles = mainPts.map(\.relAng).sorted()
        let thetaMin = sortedAngles[max(0, Int(Double(sortedAngles.count) * 0.01))]
        let thetaMax = sortedAngles[min(sortedAngles.count - 1, Int(Double(sortedAngles.count) * 0.99))]
        let spanRad = thetaMax - thetaMin
        let spanDeg = spanRad * 180.0 / .pi

        // Must fit cleanly inside camera FOV (both poles visible!)
        guard spanDeg >= 4.0 && spanDeg <= 48.0 else { return nil }

        // Front nose (closest 15% of main cluster) must sit near the middle of [thetaMin, thetaMax]
        let byDist = mainPts.sorted { $0.dist < $1.dist }
        let noseCount = max(5, Int(Double(byDist.count) * 0.15))
        let noseAngles = byDist.prefix(noseCount).map(\.relAng).sorted()
        let thetaNose = noseAngles[noseAngles.count / 2]
        let noseFrac = (thetaNose - thetaMin) / max(1e-5, spanRad)
        guard noseFrac >= 0.22 && noseFrac <= 0.78 else { return nil }

        // Use 15th percentile front distance (stable against 1–2 cm jitter & leading lichen/moss flakes)
        let mainFrontDist = byDist[max(0, Int(Double(byDist.count) * 0.15))].dist
        let alpha = spanRad * 0.5
        let sinA = sin(alpha)
        guard sinA > 0.02 && sinA < 0.75 else { return nil }

        let rSil = (mainFrontDist * sinA) / (1.0 - sinA)
        guard rSil >= config.minRadiusMeters && rSil <= config.maxRadiusMeters else { return nil }

        // Check whether LEFT and/or RIGHT outer 1°..5° flanks outside `[thetaMin, thetaMax]` are clear open air
        // (no foreground obstacle within `mainFrontDist + 0.55 m`). Evaluated INDEPENDENTLY so bushes touching
        // one flank never allow the cylinder to blow up into empty sky on the opposite open flank!
        let deg1 = 1.0 * .pi / 180.0
        let deg5 = 5.0 * .pi / 180.0
        let fgCut = mainFrontDist + 0.55
        var leftBlockers = 0
        var rightBlockers = 0
        for p in relPolar where p.dist <= fgCut {
            if p.relAng < thetaMin - deg1 && p.relAng >= thetaMin - deg5 {
                leftBlockers += 1
            } else if p.relAng > thetaMax + deg1 && p.relAng <= thetaMax + deg5 {
                rightBlockers += 1
            }
        }
        let leftOpen = leftBlockers <= 2
        let rightOpen = rightBlockers <= 2

        return SilhouetteEstimate(
            centerAngleWorld: meanAngle + (thetaMin + thetaMax) * 0.5,
            thetaMinWorld: meanAngle + thetaMin,
            thetaMaxWorld: meanAngle + thetaMax,
            halfAngleRad: alpha,
            frontDistMeters: mainFrontDist,
            tangentRadiusMeters: rSil,
            leftEdgeOpenAir: leftOpen,
            rightEdgeOpenAir: rightOpen
        )
    }

    // MARK: - Geometric Anti-False-Positive Helpers & Confidence Scoring

    private struct LinePCAStats {
        let mean: SIMD2<Double>
        let direction: SIMD2<Double>
        let normal: SIMD2<Double>
        let rms: Double
        let chordSpan: Double
        let perpDepth90: Double
    }

    private static func fit2DLinePCA(_ points: [SIMD2<Double>]) -> LinePCAStats {
        let n = Double(points.count)
        guard points.count >= 2 else {
            return LinePCAStats(mean: .zero, direction: SIMD2(1, 0), normal: SIMD2(0, 1), rms: 0, chordSpan: 0, perpDepth90: 0)
        }
        var mean = SIMD2<Double>(0, 0)
        for p in points { mean += p }
        mean /= n

        var cxx = 0.0, cxy = 0.0, cyy = 0.0
        for p in points {
            let dx = p.x - mean.x
            let dy = p.y - mean.y
            cxx += dx * dx
            cxy += dx * dy
            cyy += dy * dy
        }
        cxx /= n; cxy /= n; cyy /= n

        let trace = cxx + cyy
        let diff = cxx - cyy
        let disc = sqrt(max(0.0, diff * diff + 4.0 * cxy * cxy))
        let lambdaMax = 0.5 * (trace + disc)
        let lambdaMin = max(0.0, 0.5 * (trace - disc))

        let dir: SIMD2<Double>
        if abs(cxy) > 1e-10 {
            let v = SIMD2<Double>(lambdaMax - cyy, cxy)
            let len = hypot(v.x, v.y)
            dir = len > 1e-10 ? v / len : SIMD2(1, 0)
        } else {
            dir = cxx >= cyy ? SIMD2(1, 0) : SIMD2(0, 1)
        }
        let normal = SIMD2<Double>(-dir.y, dir.x)

        var alongVals: [Double] = []
        var perpVals: [Double] = []
        alongVals.reserveCapacity(points.count)
        perpVals.reserveCapacity(points.count)
        for p in points {
            let rel = p - mean
            alongVals.append(rel.x * dir.x + rel.y * dir.y)
            perpVals.append(rel.x * normal.x + rel.y * normal.y)
        }
        alongVals.sort()
        perpVals.sort()
        let loIdx = Int(Double(points.count - 1) * 0.05)
        let hiIdx = Int(Double(points.count - 1) * 0.95)
        let chordSpan = (alongVals.last ?? 0) - (alongVals.first ?? 0)
        let perpDepth90 = perpVals[hiIdx] - perpVals[loIdx]

        return LinePCAStats(
            mean: mean,
            direction: dir,
            normal: normal,
            rms: sqrt(lambdaMin),
            chordSpan: chordSpan,
            perpDepth90: perpDepth90
        )
    }

    /// Detects two straight wall faces meeting at a sharp corner (~55°–125°) that a circle fitter
    /// might otherwise approximate with a noisy partial arc.
    private static func isSharpPiecewiseLinearCorner(
        _ points: [SIMD2<Double>],
        lineStats: LinePCAStats,
        circleRMS: Double
    ) -> Bool {
        guard points.count >= 20 else { return false }
        // Project onto chord axis and find the apex (extremum perpendicular to chord)
        var indexed: [(pt: SIMD2<Double>, along: Double, perp: Double)] = points.map { p in
            let rel = p - lineStats.mean
            return (p, rel.x * lineStats.direction.x + rel.y * lineStats.direction.y,
                    rel.x * lineStats.normal.x + rel.y * lineStats.normal.y)
        }
        indexed.sort { $0.along < $1.along }

        // Find interior split index with maximum |perp| (within middle 60% of sorted points)
        let startIdx = max(6, indexed.count / 5)
        let endIdx = min(indexed.count - 7, (indexed.count * 4) / 5)
        guard startIdx < endIdx else { return false }

        var apexIdx = startIdx
        var bestAbsPerp = -1.0
        for i in startIdx...endIdx {
            let ap = abs(indexed[i].perp)
            if ap > bestAbsPerp {
                bestAbsPerp = ap
                apexIdx = i
            }
        }

        let leftPts = indexed[0..<apexIdx].map(\.pt)
        let rightPts = indexed[apexIdx..<indexed.count].map(\.pt)
        guard leftPts.count >= 6, rightPts.count >= 6 else { return false }

        let l1 = fit2DLinePCA(leftPts)
        let l2 = fit2DLinePCA(rightPts)
        let combinedTwoLineRMS = sqrt(
            (Double(leftPts.count) * l1.rms * l1.rms + Double(rightPts.count) * l2.rms * l2.rms) / Double(points.count)
        )
        let cosAngle = abs(l1.direction.x * l2.direction.x + l1.direction.y * l2.direction.y)
        let angleDeg = acos(min(1.0, max(0.0, cosAngle))) * 180.0 / .pi

        // Two flat faces meeting at ~55°–125° that fit MUCH better as two lines than as a circle!
        return angleDeg >= 45.0 && angleDeg <= 125.0
            && max(l1.rms, l2.rms) < 0.018
            && combinedTwoLineRMS < circleRMS * 0.45
    }

    private static func areSlicesCoherent(_ a: CrossSectionSlice, _ b: CrossSectionSlice) -> Bool {
        let centerShift = hypot(a.center2D.x - b.center2D.x, a.center2D.y - b.center2D.y)
        let maxR = max(a.radiusMeters, b.radiusMeters)
        let minR = min(a.radiusMeters, b.radiusMeters)
        let radiusRatio = maxR / max(0.05, minR)
        return centerShift <= max(0.22, 0.48 * maxR) && radiusRatio <= 2.0
    }

    private static func mostFrequentReason(_ reasons: [String]) -> String {
        var counts: [String: Int] = [:]
        for r in reasons { counts[r, default: 0] += 1 }
        return counts.max(by: { $0.value < $1.value })?.key ?? "Ingen cylindrisk trädstam hittades"
    }

    private static func computeConfidencePercent(
        slice: CrossSectionSlice,
        quality: FitQuality,
        multiHeightScore: Double
    ) -> Int {
        guard quality.isCommittable else { return 0 }

        // 1. Angular coverage score (0..35)
        let covNorm = min(1.0, max(0.0, (slice.angularCoverageDegrees - 45.0) / 225.0))
        let covPts = covNorm * 35.0

        // 2. Radial fit precision score (0..25)
        let relRMS = slice.residualRMSMeters / max(0.08, slice.radiusMeters)
        let rmsNorm = min(1.0, max(0.0, 1.0 - (relRMS / 0.12)))
        let rmsPts = rmsNorm * 25.0

        // 3. Cylindrical-vs-planar gain score (0..15)
        let gainRatio = slice.lineFitRMSMeters / max(0.005, slice.residualRMSMeters)
        let gainNorm = min(1.0, max(0.0, (gainRatio - 1.3) / 4.5))
        let gainPts = gainNorm * 15.0

        // 4. Independent viewpoints score (0..15)
        let vpPts: Double
        switch slice.independentViewpointsInSlice {
        case ...0: vpPts = 0
        case 1: vpPts = 4
        case 2: vpPts = 9
        case 3: vpPts = 13
        default: vpPts = 15
        }

        // 5. Multi-height vertical coherence score (0..10) + straight-on both-poles silhouette bonus (0..8)
        let mhPts = min(1.0, max(0.0, multiHeightScore)) * 10.0
        let poleBonus = slice.hasBothSilhouettePoles ? 8.0 : 0.0

        var total = Int((covPts + rmsPts + gainPts + vpPts + mhPts + poleBonus).rounded())
        if slice.isIrregularCrossSection {
            total = min(total, 78)
        }
        // Keep confidence score aligned with discrete FitQuality tier
        switch quality {
        case .insufficient: return 0
        case .provisional: return min(68, max(35, total))
        case .good: return min(84, max(62, total))
        case .high: return min(99, max(82, total))
        }
    }

    private static func classifyQuality(slice: CrossSectionSlice, config: Config) -> FitQuality {
        let cov = slice.angularCoverageDegrees
        let rms = slice.residualRMSMeters
        let maxRmsForProvisional = max(0.055, slice.radiusMeters * 0.14)
        // Straight-on single-viewpoint scans with BOTH trunk edges ("oba bieguny") visible
        // work cleanly without walking around the tree (down to 45°); otherwise require minArcDegreesForProvisional (55°).
        let effectiveMinArc = slice.hasBothSilhouettePoles
            ? min(config.minArcDegreesForProvisional, 45.0)
            : config.minArcDegreesForProvisional

        guard slice.inlierPoints2D.count >= config.minInliersForFit,
              cov >= effectiveMinArc,
              rms <= maxRmsForProvisional else {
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
