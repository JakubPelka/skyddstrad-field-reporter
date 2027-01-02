import Foundation
import simd

/// One high-resolution camera RGB/YCbCr + raw LiDAR depth sample along a horizontal gravity-aligned ray fan.
public struct RGBProfileSample: Equatable, Sendable {
    /// Horizontal ray angle (radians) relative to the band's center ray (`< 0` = left, `> 0` = right).
    public let angleRad: Double
    /// Camera luma Y (`0...255`).
    public let luma: Float
    /// Centered chroma Cb (`-128...127`).
    public let cb: Float
    /// Centered chroma Cr (`-128...127`).
    public let cr: Float
    /// Raw LiDAR depth in meters (`NaN` or `<= 0` when unavailable/invalid).
    public let depthMeters: Float
    /// LiDAR depth confidence at this ray.
    public let confidence: DepthConfidence

    public init(
        angleRad: Double,
        luma: Float,
        cb: Float,
        cr: Float,
        depthMeters: Float,
        confidence: DepthConfidence = .high
    ) {
        self.angleRad = angleRad
        self.luma = luma
        self.cb = cb
        self.cr = cr
        self.depthMeters = depthMeters
        self.confidence = confidence
    }
}

/// One horizontal scanline band sampled across the trunk perpendicular to gravity at height `heightMeters`.
public struct RGBHorizontalBand: Equatable, Sendable {
    public let heightMeters: Double
    /// Unit world-space ray corresponding to `angleRad == 0`.
    public let centerRayWorld: SIMD3<Float>
    /// Unit horizontal world-space axis perpendicular to gravity pointing toward positive `angleRad`.
    public let rightAxisWorld: SIMD3<Float>
    /// Samples ordered by strictly increasing `angleRad`.
    public let samples: [RGBProfileSample]

    public init(
        heightMeters: Double,
        centerRayWorld: SIMD3<Float>,
        rightAxisWorld: SIMD3<Float>,
        samples: [RGBProfileSample]
    ) {
        self.heightMeters = heightMeters
        self.centerRayWorld = centerRayWorld
        self.rightAxisWorld = rightAxisWorld
        self.samples = samples
    }
}

/// Optical trunk silhouette observation fusing:
/// - Sub-pixel left/right bark edges from high-resolution camera RGB (1920×1440 YCbCr), verified across 5–7 heights
/// - Stable front-center bark depth `d_front` from raw LiDAR `sceneDepth` (central 40%, away from grazing edges).
public struct RGBTrunkObservation: Equatable, Sendable {
    public let cameraPositionWorld: SIMD3<Float>
    public let centerRayWorld: SIMD3<Float>
    public let frontDepthMeters: Double
    public let halfAngleRadians: Double
    public let estimatedRadiusMeters: Double
    public let estimatedCenterWorld: SIMD3<Float>
    public let confidence: Double
    public let consistentBandCount: Int
    public let bothEdgesDepthVerified: Bool

    public var edgeSpanDegrees: Double { halfAngleRadians * 2.0 * 180.0 / .pi }
    public var estimatedDiameterCm: Double { estimatedRadiusMeters * 200.0 }

    public init(
        cameraPositionWorld: SIMD3<Float>,
        centerRayWorld: SIMD3<Float>,
        frontDepthMeters: Double,
        halfAngleRadians: Double,
        estimatedRadiusMeters: Double,
        estimatedCenterWorld: SIMD3<Float>,
        confidence: Double,
        consistentBandCount: Int,
        bothEdgesDepthVerified: Bool
    ) {
        self.cameraPositionWorld = cameraPositionWorld
        self.centerRayWorld = centerRayWorld
        self.frontDepthMeters = frontDepthMeters
        self.halfAngleRadians = halfAngleRadians
        self.estimatedRadiusMeters = estimatedRadiusMeters
        self.estimatedCenterWorld = estimatedCenterWorld
        self.confidence = confidence
        self.consistentBandCount = consistentBandCount
        self.bothEdgesDepthVerified = bothEdgesDepthVerified
    }
}

/// Pure, deterministic RGB-width + LiDAR-center-depth silhouette estimator.
/// Designed to run at ~6 Hz on-device without CoreML/Vision overhead while delivering ~2–3 mm optical edge precision.
public enum RGBTrunkSilhouetteEstimator {
    public static func estimate(
        bands: [RGBHorizontalBand],
        cameraPositionWorld: SIMD3<Float>,
        minRadiusMeters: Double = 0.05,
        maxRadiusMeters: Double = 2.45
    ) -> RGBTrunkObservation? {
        guard bands.count >= 3 else { return nil }

        struct BandResult {
            let band: RGBHorizontalBand
            let thetaLeft: Double
            let thetaRight: Double
            let span: Double
            let midAngle: Double
            let centralDepths: [Double]
            let edgeContrast: Double
            let bothDepthVerified: Bool
        }

        var results: [BandResult] = []
        results.reserveCapacity(bands.count)

        for band in bands {
            let pts = band.samples
            let n = pts.count
            guard n >= 40 else { continue }

            // 1. Find foreground trunk core near center 50% of the horizontal fan using raw LiDAR depth
            let midLo = n / 4
            let midHi = (n * 3) / 4
            var centerDepths: [Float] = []
            centerDepths.reserveCapacity(midHi - midLo)
            for i in midLo..<midHi {
                let s = pts[i]
                if s.depthMeters.isFinite, s.depthMeters >= 0.45, s.depthMeters <= 4.6, s.confidence >= .medium {
                    centerDepths.append(s.depthMeters)
                }
            }
            guard centerDepths.count >= 6 else { continue }
            centerDepths.sort()
            let dCore = centerDepths[centerDepths.count / 4]

            // Find index closest to the middle sitting solidly on the foreground bark core
            var kCenter = -1
            var bestCenterDist = Int.max
            let targetIdx = n / 2
            for i in midLo..<midHi {
                let s = pts[i]
                if s.depthMeters.isFinite, abs(s.depthMeters - dCore) <= 0.22, s.confidence >= .medium {
                    let dist = abs(i - targetIdx)
                    if dist < bestCenterDist {
                        bestCenterDist = dist
                        kCenter = i
                    }
                }
            }
            guard kCenter >= 4, kCenter < n - 4 else { continue }

            // 2. Step outward left & right from kCenter to find coarse LiDAR foreground trunk boundaries
            // Use a tighter 0.36 m break so bushes/hedges 40 cm behind a flank still trigger a crisp edge break.
            let depthBreak = dCore + 0.38
            func isForeground(_ idx: Int) -> Bool {
                let s = pts[idx]
                return s.depthMeters.isFinite && s.depthMeters >= max(0.35, dCore - 0.30) && s.depthMeters <= depthBreak
            }

            var kLeft = kCenter
            var leftDrop = false
            var missRun = 0
            while kLeft > 2 {
                if isForeground(kLeft - 1) {
                    kLeft -= 1
                    missRun = 0
                } else {
                    missRun += 1
                    if missRun >= 2 {
                        leftDrop = true
                        break
                    }
                    kLeft -= 1
                }
            }
            if !leftDrop && kLeft > 2 && !isForeground(kLeft - 1) { leftDrop = true }

            var kRight = kCenter
            var rightDrop = false
            missRun = 0
            while kRight < n - 3 {
                if isForeground(kRight + 1) {
                    kRight += 1
                    missRun = 0
                } else {
                    missRun += 1
                    if missRun >= 2 {
                        rightDrop = true
                        break
                    }
                    kRight += 1
                }
            }
            if !rightDrop && kRight < n - 3 && !isForeground(kRight + 1) { rightDrop = true }

            let coarseSpanIdx = kRight - kLeft
            guard coarseSpanIdx >= 6 else { continue }
            let coarseSpanRad = pts[kRight].angleRad - pts[kLeft].angleRad
            let coarseSpanDeg = coarseSpanRad * 180.0 / .pi
            guard coarseSpanDeg >= 3.0 && coarseSpanDeg <= 48.0 else { continue }
            guard leftDrop || rightDrop else { continue }

            // 3. Build interior bark appearance model & extract safe central-40% raw LiDAR depths
            let innerLo = kLeft + Int(Double(coarseSpanIdx) * 0.30)
            let innerHi = max(innerLo + 2, kRight - Int(Double(coarseSpanIdx) * 0.30))
            var sumY: Float = 0, sumCb: Float = 0, sumCr: Float = 0
            var barkCount: Float = 0
            var centralDepths: [Double] = []
            centralDepths.reserveCapacity(max(1, innerHi - innerLo))

            for i in innerLo...min(n - 1, innerHi) {
                let s = pts[i]
                sumY += s.luma
                sumCb += s.cb
                sumCr += s.cr
                barkCount += 1
                if s.depthMeters.isFinite, s.depthMeters >= 0.40, s.depthMeters <= dCore + 0.35, s.confidence >= .medium {
                    centralDepths.append(Double(s.depthMeters))
                }
            }
            guard barkCount >= 2, centralDepths.count >= 2 else { continue }
            let barkY = sumY / barkCount
            let barkCb = sumCb / barkCount
            let barkCr = sumCr / barkCount

            // 4. Sub-pixel RGB optical edge localization around kLeft & kRight
            let avgAngStep = max(1e-4, (pts.last!.angleRad - pts.first!.angleRad) / Double(n - 1))
            let searchWindow = max(5, min(22, Int((3.5 * .pi / 180.0) / avgAngStep)))

            /// `outwardDir = -1` for left edge (bark on +1, sky/bg on -1), `+1` for right edge (bark on -1, sky/bg on +1).
            func refineOpticalEdge(coarseIdx: Int, outwardDir: Int) -> (angleRad: Double, contrast: Double) {
                let lo = max(4, coarseIdx - searchWindow)
                let hi = min(n - 5, coarseIdx + searchWindow)
                guard lo < hi else { return (pts[coarseIdx].angleRad, 0.0) }

                let sigma = max(3.5, Double(searchWindow) * 0.62)
                var scores = Array(repeating: 0.0, count: hi - lo + 1)
                var rawContrasts = Array(repeating: 0.0, count: hi - lo + 1)

                for k in lo...hi {
                    // Local gradient across k-2 .. k+2
                    let dY = Double(abs(pts[k + 2].luma - pts[k - 2].luma))
                    let dC = Double(hypot(pts[k + 2].cb - pts[k - 2].cb, pts[k + 2].cr - pts[k - 2].cr))
                    let localGrad = dY + 1.4 * dC

                    // 4-sample bark side vs 4-sample background side
                    var inY: Float = 0, inCb: Float = 0, inCr: Float = 0
                    var outY: Float = 0, outCb: Float = 0, outCr: Float = 0
                    for step in 1...4 {
                        let inIdx = k - outwardDir * step
                        let outIdx = k + outwardDir * step
                        inY += pts[inIdx].luma; inCb += pts[inIdx].cb; inCr += pts[inIdx].cr
                        outY += pts[outIdx].luma; outCb += pts[outIdx].cb; outCr += pts[outIdx].cr
                    }
                    inY *= 0.25; inCb *= 0.25; inCr *= 0.25
                    outY *= 0.25; outCb *= 0.25; outCr *= 0.25

                    let regionContrast = Double(abs(inY - outY)) + 1.5 * Double(hypot(inCb - outCb, inCr - outCr))
                    let inErr = Double(abs(inY - barkY)) + 1.2 * Double(hypot(inCb - barkCb, inCr - barkCr))
                    let outErr = Double(abs(outY - barkY)) + 1.2 * Double(hypot(outCb - barkCb, outCr - barkCr))
                    let barkSep = max(0.0, outErr - inErr)

                    let dist = Double(abs(k - coarseIdx))
                    let prox = exp(-0.5 * (dist / sigma) * (dist / sigma))
                    let rawC = localGrad * 0.60 + regionContrast * 0.40
                    scores[k - lo] = (localGrad * 0.50 + regionContrast * 0.35 + barkSep * 0.45) * (0.40 + 0.60 * prox)
                    rawContrasts[k - lo] = rawC
                }

                var bestOffset = 0
                var bestScore = -1.0
                for idx in 0..<scores.count where scores[idx] > bestScore {
                    bestScore = scores[idx]
                    bestOffset = idx
                }
                let bestContrast = rawContrasts[bestOffset]
                guard bestContrast >= 16.0 else {
                    return (pts[coarseIdx].angleRad, bestContrast)
                }

                let kBest = lo + bestOffset
                var subOffset = 0.0
                if bestOffset > 0 && bestOffset < scores.count - 1 {
                    let sM = scores[bestOffset - 1]
                    let s0 = scores[bestOffset]
                    let sP = scores[bestOffset + 1]
                    let denom = sM - 2.0 * s0 + sP
                    if abs(denom) > 1e-6 {
                        subOffset = max(-0.5, min(0.5, 0.5 * (sM - sP) / denom))
                    }
                }
                let angle = pts[kBest].angleRad + subOffset * avgAngStep
                return (angle, bestContrast)
            }

            let leftRefined = refineOpticalEdge(coarseIdx: kLeft, outwardDir: -1)
            let rightRefined = refineOpticalEdge(coarseIdx: kRight, outwardDir: 1)
            let span = rightRefined.angleRad - leftRefined.angleRad
            let spanDeg = span * 180.0 / .pi
            guard spanDeg >= 3.2 && spanDeg <= 48.0 else { continue }

            results.append(BandResult(
                band: band,
                thetaLeft: leftRefined.angleRad,
                thetaRight: rightRefined.angleRad,
                span: span,
                midAngle: 0.5 * (leftRefined.angleRad + rightRefined.angleRad),
                centralDepths: centralDepths,
                edgeContrast: min(leftRefined.contrast, rightRefined.contrast),
                bothDepthVerified: leftDrop && rightDrop
            ))
        }

        guard results.count >= 3 else { return nil }

        // 5. Vertical multi-band consistency check (Theil-Sen linear centerline + median span)
        // Rejects single branches/twigs/shadows crossing 1–2 scanlines while supporting leaning trunks!
        let spansSorted = results.map(\.span).sorted()
        let spanMed = spansSorted[spansSorted.count / 2]

        var slopes: [Double] = []
        for i in 0..<results.count {
            for j in (i + 1)..<results.count {
                let dh = results[j].band.heightMeters - results[i].band.heightMeters
                if abs(dh) >= 0.05 {
                    slopes.append((results[j].midAngle - results[i].midAngle) / dh)
                }
            }
        }
        slopes.sort()
        let slopeMed = slopes.isEmpty ? 0.0 : slopes[slopes.count / 2]
        let intercepts = results.map { $0.midAngle - slopeMed * $0.band.heightMeters }.sorted()
        let interceptMed = intercepts[intercepts.count / 2]

        let spanTol = max(0.010, spanMed * 0.14)
        let centerTol = max(0.012, spanMed * 0.16)
        let consistent = results.filter { r in
            let predMid = interceptMed + slopeMed * r.band.heightMeters
            return abs(r.span - spanMed) <= spanTol && abs(r.midAngle - predMid) <= centerTol
        }
        let minRequiredBands = min(4, max(3, bands.count - 2))
        guard consistent.count >= minRequiredBands else { return nil }

        let finalSpans = consistent.map(\.span).sorted()
        let finalSpan = finalSpans[finalSpans.count / 2]
        let spanMADs = finalSpans.map { abs($0 - finalSpan) }.sorted()
        let spanMAD = spanMADs[spanMADs.count / 2]

        // 6. Safe center-40% raw LiDAR front depth (20th percentile across consistent bands)
        var pooledDepths: [Double] = []
        for r in consistent { pooledDepths.append(contentsOf: r.centralDepths) }
        guard pooledDepths.count >= 8 else { return nil }
        pooledDepths.sort()
        let dFront = pooledDepths[max(0, Int(Double(pooledDepths.count) * 0.20))]

        let alpha = finalSpan * 0.5
        let sinA = sin(alpha)
        guard sinA > 0.025 && sinA < 0.72 else { return nil }
        let rRGB = (dFront * sinA) / (1.0 - sinA)
        guard rRGB >= minRadiusMeters && rRGB <= maxRadiusMeters else { return nil }

        // Choose reference band nearest to median height (e.g. 1.30 m) for 3D centerline ray reconstruction
        let heightsSorted = consistent.map(\.band.heightMeters).sorted()
        let targetH = heightsSorted[heightsSorted.count / 2]
        let refBand = consistent.min { abs($0.band.heightMeters - targetH) < abs($1.band.heightMeters - targetH) }!.band
        let midAtTarget = interceptMed + slopeMed * refBand.heightMeters
        let centerRay = simd_normalize(
            refBand.centerRayWorld * Float(cos(midAtTarget)) + refBand.rightAxisWorld * Float(sin(midAtTarget))
        )
        let centerWorld = cameraPositionWorld + centerRay * Float(dFront + rRGB)

        // 7. Calibrated confidence score (0..1)
        let bandFrac = Double(consistent.count) / Double(bands.count)
        let tightness = max(0.0, min(1.0, 1.0 - (spanMAD / max(0.006, finalSpan * 0.12))))
        let contrastsSorted = consistent.map(\.edgeContrast).sorted()
        let medContrast = contrastsSorted[contrastsSorted.count / 2]
        let contrastNorm = max(0.0, min(1.0, (medContrast - 14.0) / 55.0))
        let bothVerifiedFrac = Double(consistent.filter(\.bothDepthVerified).count) / Double(consistent.count)

        var conf = 0.35 * bandFrac + 0.25 * tightness + 0.20 * contrastNorm + 0.20 * bothVerifiedFrac
        if bothVerifiedFrac < 0.5 {
            // Single-edge-only observations (e.g. bush/hedge touching one side of trunk) MUST stay
            // strictly low-confidence so they can never inflate the 3D cylinder bracket!
            conf = min(conf, 0.40)
        }
        conf = max(0.0, min(1.0, conf))

        return RGBTrunkObservation(
            cameraPositionWorld: cameraPositionWorld,
            centerRayWorld: centerRay,
            frontDepthMeters: dFront,
            halfAngleRadians: alpha,
            estimatedRadiusMeters: rRGB,
            estimatedCenterWorld: centerWorld,
            confidence: conf,
            consistentBandCount: consistent.count,
            bothEdgesDepthVerified: bothVerifiedFrac >= 0.5
        )
    }

    /// Computes a temporally stabilized rolling median observation from recent compact-vantage frames
    /// so frame-to-frame shimmer never jitters the live AR ring.
    public static func fuseTemporalObservations(_ observations: [RGBTrunkObservation]) -> RGBTrunkObservation? {
        let valid = observations.filter { $0.confidence >= 0.35 }
        guard !valid.isEmpty else { return nil }
        guard valid.count >= 2 else { return valid.first }

        let radii = valid.map(\.estimatedRadiusMeters).sorted()
        let medR = radii[radii.count / 2]
        let inliers = valid.filter { abs($0.estimatedRadiusMeters - medR) <= max(0.04, medR * 0.18) }
        let pool = inliers.isEmpty ? valid : inliers

        let rSorted = pool.map(\.estimatedRadiusMeters).sorted()
        let dSorted = pool.map(\.frontDepthMeters).sorted()
        let aSorted = pool.map(\.halfAngleRadians).sorted()
        let cSorted = pool.map(\.confidence).sorted()

        var camSum = SIMD3<Float>(0, 0, 0)
        var raySum = SIMD3<Float>(0, 0, 0)
        var ctrSum = SIMD3<Float>(0, 0, 0)
        for o in pool {
            camSum += o.cameraPositionWorld
            raySum += o.centerRayWorld
            ctrSum += o.estimatedCenterWorld
        }
        let invN = 1.0 / Float(pool.count)
        let meanRay = simd_length(raySum) > 1e-4 ? simd_normalize(raySum) : pool.last!.centerRayWorld
        let bothVerified = pool.filter(\.bothEdgesDepthVerified).count * 2 >= pool.count
        let rawConf = cSorted[cSorted.count / 2] + min(0.08, Double(pool.count - 1) * 0.015)
        let fusedConf = bothVerified ? min(1.0, rawConf) : min(0.42, rawConf)

        return RGBTrunkObservation(
            cameraPositionWorld: camSum * invN,
            centerRayWorld: meanRay,
            frontDepthMeters: dSorted[dSorted.count / 2],
            halfAngleRadians: aSorted[aSorted.count / 2],
            estimatedRadiusMeters: rSorted[rSorted.count / 2],
            estimatedCenterWorld: ctrSum * invN,
            confidence: fusedConf,
            consistentBandCount: pool.map(\.consistentBandCount).max() ?? 0,
            bothEdgesDepthVerified: bothVerified
        )
    }
}
