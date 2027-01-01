import XCTest
import simd
@testable import RSTLiDARCore

final class RSTLiDARCoreTests: XCTestCase {

    // MARK: - Deterministic Synthetic Cloud Generator

    private func makeGroundPoints(
        centerXZ: SIMD2<Float> = SIMD2(0, -2.5),
        groundY: Float = 0.0,
        radius: Float = 2.0,
        step: Float = 0.14
    ) -> [MeasuredPoint] {
        var pts: [MeasuredPoint] = []
        var x = -radius
        while x <= radius {
            var z = -radius
            while z <= radius {
                if hypot(x, z) <= radius {
                    pts.append(MeasuredPoint(
                        position: SIMD3(centerXZ.x + x, groundY, centerXZ.y + z),
                        confidence: .high,
                        viewpointIndex: 0
                    ))
                }
                z += step
            }
            x += step
        }
        return pts
    }

    private func makeCylinderPoints(
        base: SIMD3<Float>,
        axis: SIMD3<Float> = SIMD3(0, 1, 0),
        radiusAtHeight: (Double) -> Double,
        heightRange: ClosedRange<Double> = 0.25...2.0,
        heightStep: Double = 0.025,
        angleRangeDeg: ClosedRange<Double> = 0...360,
        angleStepDeg: Double = 5.0,
        radialNoise: (Double, Double) -> Double = { _, _ in 0.0 },
        viewpointCount: Int = 4
    ) -> [MeasuredPoint] {
        let ax = simd_normalize(axis)
        let ref = abs(ax.x) < 0.8 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 0, 1)
        let u = simd_normalize(simd_cross(ref, ax))
        let v = simd_normalize(simd_cross(ax, u))

        var pts: [MeasuredPoint] = []
        var h = heightRange.lowerBound
        while h <= heightRange.upperBound {
            let baseR = radiusAtHeight(h)
            var deg = angleRangeDeg.lowerBound
            while deg < angleRangeDeg.upperBound {
                let rad = deg * .pi / 180.0
                let r = baseR + radialNoise(h, rad)
                let offset = u * Float(cos(rad) * r) + v * Float(sin(rad) * r)
                let pos = base + ax * Float(h) + offset
                let frac = (deg - angleRangeDeg.lowerBound) / max(1.0, angleRangeDeg.upperBound - angleRangeDeg.lowerBound)
                let vp = UInt16(min(max(0, Int(frac * Double(viewpointCount))), max(0, viewpointCount - 1)))
                pts.append(MeasuredPoint(position: pos, confidence: .high, viewpointIndex: vp))
                deg += angleStepDeg
            }
            h += heightStep
        }
        return pts
    }

    // MARK: - Stage A: Geometry, Slicing, Tilted Stems, Veteran Protocol & Clutter Rejection

    func testFullCylinderDBHAccuracyAnd2D3DAlignment() throws {
        let base = SIMD3<Float>(0, 0, -2.5)
        let trueRadius = 0.55 // Ø 110 cm, circumference 345.58 cm
        var cloud = makeGroundPoints(centerXZ: SIMD2(0, -2.5))
        cloud += makeCylinderPoints(base: base, radiusAtHeight: { _ in trueRadius }, viewpointCount: 6)

        let fit = TrunkFittingEngine.fit(
            points: cloud,
            targetRayOrigin: SIMD3(0, 1.3, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            heightMode: .dbh130cm
        )

        XCTAssertTrue(fit.isValid)
        XCTAssertEqual(fit.quality, .high)
        XCTAssertEqual(try XCTUnwrap(fit.diameterCm), 110.0, accuracy: 1.5)
        XCTAssertEqual(try XCTUnwrap(fit.circumferenceCm), 345.58, accuracy: 4.5)
        XCTAssertEqual(try XCTUnwrap(fit.actualMeasurementHeightMeters), 1.30, accuracy: 0.02)
        XCTAssertGreaterThanOrEqual(fit.angularCoverageDegrees, 330.0)
        XCTAssertFalse(fit.isIrregularCrossSection)

        let slice = try XCTUnwrap(fit.slice)
        XCTAssertEqual(slice.measurementHeightMeters, try XCTUnwrap(fit.actualMeasurementHeightMeters), accuracy: 0.001)
        XCTAssertFalse(slice.measuredArcs.isEmpty)
        XCTAssertTrue(slice.inferredArcs.isEmpty)
    }

    func testPartialArcSeparatesMeasuredAndInferredArcsHonestly() throws {
        let base = SIMD3<Float>(0, 0, -2.2)
        let trueRadius = 0.42 // Ø 84 cm, circ 263.89 cm
        var cloud = makeGroundPoints(centerXZ: SIMD2(0, -2.2))
        // Only 125° visible (single-side / slow sweep around front)
        cloud += makeCylinderPoints(
            base: base,
            radiusAtHeight: { _ in trueRadius },
            angleRangeDeg: 20...145,
            viewpointCount: 3
        )

        let fit = TrunkFittingEngine.fit(
            points: cloud,
            targetRayOrigin: SIMD3(0, 1.2, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            heightMode: .dbh130cm
        )

        XCTAssertTrue(fit.isValid)
        XCTAssertTrue(fit.quality == .provisional || fit.quality == .good)
        XCTAssertEqual(try XCTUnwrap(fit.diameterCm), 84.0, accuracy: 3.0)
        XCTAssertEqual(try XCTUnwrap(fit.circumferenceCm), 263.89, accuracy: 9.0)

        let slice = try XCTUnwrap(fit.slice)
        // Must clearly separate measured arc (~125°) from inferred rear arc (~235°)
        XCTAssertGreaterThanOrEqual(slice.angularCoverageDegrees, 100.0)
        XCTAssertLessThanOrEqual(slice.angularCoverageDegrees, 150.0)
        XCTAssertFalse(slice.measuredArcs.isEmpty)
        XCTAssertFalse(slice.inferredArcs.isEmpty)
        // Observed arc perimeter must be clearly smaller than full circular model circumference!
        XCTAssertLessThan(try XCTUnwrap(fit.observedArcLengthCm), try XCTUnwrap(fit.circumferenceCm) * 0.6)
    }

    func testTiltedLeaningStemSlicesPerpendicularToStemAxis() throws {
        let tiltDeg = 18.0
        let tiltRad = Float(tiltDeg * .pi / 180.0)
        let tiltedAxis = simd_normalize(SIMD3<Float>(sin(tiltRad), cos(tiltRad), 0))
        let base = SIMD3<Float>(0, 0, -2.4)
        let trueRadius = 0.40 // Ø 80 cm, circ 251.33 cm

        var cloud = makeGroundPoints(centerXZ: SIMD2(0, -2.4))
        cloud += makeCylinderPoints(
            base: base,
            axis: tiltedAxis,
            radiusAtHeight: { _ in trueRadius },
            angleRangeDeg: 0...360,
            viewpointCount: 5
        )

        let fit = TrunkFittingEngine.fit(
            points: cloud,
            targetRayOrigin: SIMD3(0.3, 1.1, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            heightMode: .dbh130cm
        )

        XCTAssertTrue(fit.isValid)
        XCTAssertEqual(try XCTUnwrap(fit.stemTiltDegrees), tiltDeg, accuracy: 3.5)
        XCTAssertEqual(try XCTUnwrap(fit.diameterCm), 80.0, accuracy: 2.0)
        XCTAssertEqual(try XCTUnwrap(fit.circumferenceCm), 251.33, accuracy: 6.0)
    }

    func testNarrowestSectionUpTo130cmFindsWaistBelowForkAndAboveButtress() throws {
        let base = SIMD3<Float>(0, 0, -2.5)
        // Flared buttress at 0.5m (R=0.70m), narrow waist at 0.90m (R=0.45m -> circ 282.7cm), widening at 1.3m (R=0.60m -> circ 377.0cm)
        let profile: (Double) -> Double = { h in
            if h < 0.70 { return 0.70 }
            if h <= 1.05 { return 0.45 }
            return 0.60
        }
        var cloud = makeGroundPoints(centerXZ: SIMD2(0, -2.5))
        cloud += makeCylinderPoints(base: base, radiusAtHeight: profile, viewpointCount: 5)

        let narrowFit = TrunkFittingEngine.fit(
            points: cloud,
            targetRayOrigin: SIMD3(0, 1.1, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            heightMode: .narrowestUpTo130cm
        )
        let dbhFit = TrunkFittingEngine.fit(
            points: cloud,
            targetRayOrigin: SIMD3(0, 1.1, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            heightMode: .dbh130cm
        )

        XCTAssertTrue(narrowFit.isValid)
        XCTAssertTrue(dbhFit.isValid)
        XCTAssertLessThan(try XCTUnwrap(narrowFit.actualMeasurementHeightMeters), 1.15)
        XCTAssertEqual(try XCTUnwrap(narrowFit.diameterCm), 90.0, accuracy: 3.0)
        XCTAssertEqual(try XCTUnwrap(dbhFit.diameterCm), 120.0, accuracy: 3.0)
    }

    func testClutteredStemWithShrubAndNeighbouringTrunkSelectsAimedTarget() throws {
        // Target trunk at (0, 0, -2.6), R = 0.50 m (Ø 100 cm)
        var cloud = makeGroundPoints(centerXZ: SIMD2(0, -2.6), radius: 2.5)
        cloud += makeCylinderPoints(base: SIMD3(0, 0, -2.6), radiusAtHeight: { _ in 0.50 }, viewpointCount: 5)

        // Competing neighbouring thinner stem at (+1.45, 0, -2.2), R = 0.20 m (closer to camera!)
        cloud += makeCylinderPoints(base: SIMD3(1.45, 0, -2.2), radiusAtHeight: { _ in 0.20 }, viewpointCount: 4)

        // Low shrub clutter in front of target (height 0.25..0.60 m, random scatter)
        for i in 0..<80 {
            let fx = Float((i % 9) - 4) * 0.08
            let fy = 0.25 + Float((i / 9) % 5) * 0.07
            let fz = -1.6 + Float(i % 4) * 0.06
            cloud.append(MeasuredPoint(position: SIMD3(fx, fy, fz), confidence: .medium, viewpointIndex: 0))
        }

        let fit = TrunkFittingEngine.fit(
            points: cloud,
            targetRayOrigin: SIMD3(0, 1.3, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            heightMode: .dbh130cm
        )

        XCTAssertTrue(fit.isValid)
        // Must measure the aimed 100 cm trunk, NOT the 40 cm neighbouring stem!
        XCTAssertEqual(try XCTUnwrap(fit.diameterCm), 100.0, accuracy: 3.0)
    }

    func testMissingGroundAndInsufficientArcAreRejectedHonestly() {
        // 1. Missing ground -> rejected with .includeGroundBase
        let noGroundCloud = makeCylinderPoints(
            base: SIMD3(0, 0, -2.2),
            radiusAtHeight: { _ in 0.45 },
            heightRange: 1.0...1.6,
            viewpointCount: 4
        )
        let noGroundFit = TrunkFittingEngine.fit(
            points: noGroundCloud,
            targetRayOrigin: SIMD3(0, 1.3, 0),
            targetRayDirection: SIMD3(0, 0, -1)
        )
        XCTAssertFalse(noGroundFit.isValid)
        XCTAssertEqual(noGroundFit.quality, .insufficient)
        XCTAssertEqual(noGroundFit.guidance, .includeGroundBase)

        // 2. Tiny 25° arc -> rejected as .insufficient
        var tinyArc = makeGroundPoints(centerXZ: SIMD2(0, -2.2))
        tinyArc += makeCylinderPoints(
            base: SIMD3(0, 0, -2.2),
            radiusAtHeight: { _ in 0.50 },
            angleRangeDeg: 80...105,
            viewpointCount: 1
        )
        let tinyFit = TrunkFittingEngine.fit(
            points: tinyArc,
            targetRayOrigin: SIMD3(0, 1.2, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            heightMode: .dbh130cm
        )
        XCTAssertFalse(tinyFit.isValid)
        XCTAssertEqual(tinyFit.quality, .insufficient)
    }

    func testIrregularStemQualificationAndSSTThresholdWarning() throws {
        // Trunk right near 314 cm giant-tree threshold (R = 0.50 m -> 314.16 cm) with fluted irregularity
        var cloud = makeGroundPoints(centerXZ: SIMD2(0, -2.5))
        cloud += makeCylinderPoints(
            base: SIMD3(0, 0, -2.5),
            radiusAtHeight: { _ in 0.50 },
            radialNoise: { _, rad in 0.045 * sin(3.0 * rad) }, // fluted 3-lobed bark
            viewpointCount: 5
        )

        let fit = TrunkFittingEngine.fit(
            points: cloud,
            targetRayOrigin: SIMD3(0, 1.3, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            heightMode: .dbh130cm
        )

        XCTAssertTrue(fit.isValid)
        XCTAssertTrue(fit.isIrregularCrossSection)
        XCTAssertNotNil(fit.irregularityNote)
        XCTAssertNotNil(fit.sstThresholdWarning)
        XCTAssertTrue(fit.sstThresholdWarning?.contains("314") == true)
    }

    func testVoxelAccumulatorRejectsLowConfidenceAndDeduplicatesStationaryViewpoints() {
        var acc = VoxelPointAccumulator(voxelSizeMeters: 0.02, maxPoints: 1000)
        let vp0 = acc.registerViewpoint(cameraPosition: SIMD3(0, 1.3, 0))
        let vp0Duplicate = acc.registerViewpoint(cameraPosition: SIMD3(0.05, 1.31, -0.04))
        let vp1 = acc.registerViewpoint(cameraPosition: SIMD3(0.8, 1.3, -0.2))

        XCTAssertEqual(vp0, vp0Duplicate)
        XCTAssertNotEqual(vp0, vp1)
        XCTAssertEqual(acc.independentViewpointCount, 2)

        acc.append([
            MeasuredPoint(position: SIMD3(0.1, 1.0, -1.995), confidence: .low, viewpointIndex: vp0),
            MeasuredPoint(position: SIMD3(0.1, 1.0, -1.995), confidence: .medium, viewpointIndex: vp0),
            MeasuredPoint(position: SIMD3(0.105, 1.005, -1.990), confidence: .high, viewpointIndex: vp1)
        ])
        XCTAssertEqual(acc.pointCount, 1)
        XCTAssertEqual(acc.allMeasuredPoints().first?.confidence, .high)
    }

    // MARK: - Stage A Negative Cases: Meadow, Flat Wall, 4-Wall Room Corner, Exterior Corner & Confidence

    func testFlatMeadowWithNoTreeReportsNoSuitableCandidate() {
        var cloud: [MeasuredPoint] = []
        var x: Float = -2.2
        var idx = 0
        while x <= 2.2 {
            var z: Float = -4.2
            while z <= -0.6 {
                // Grass/meadow undulation ±4 cm, no vertical trunk
                let y = Float(sin(Double(x * 2.1 + z * 1.7)) * 0.04)
                cloud.append(MeasuredPoint(position: SIMD3(x, y, z), confidence: .high, viewpointIndex: UInt16(idx % 3)))
                idx += 1
                z += 0.14
            }
            x += 0.14
        }

        let fit = TrunkFittingEngine.fit(
            points: cloud,
            targetRayOrigin: SIMD3(0, 1.3, 0),
            targetRayDirection: simd_normalize(SIMD3(0, -0.5, -1)),
            cameraPositions: [SIMD3(0, 1.3, 0), SIMD3(0.4, 1.3, -0.2), SIMD3(-0.4, 1.3, -0.2)],
            heightMode: .narrowestUpTo130cm
        )

        XCTAssertFalse(fit.isValid)
        XCTAssertEqual(fit.quality, .insufficient)
        XCTAssertEqual(fit.confidencePercent, 0)
        XCTAssertEqual(fit.guidance, .noSuitableTrunkCandidate)
        XCTAssertNil(fit.slice)
        XCTAssertNotNil(fit.rejectionReason)
    }

    func testSingleFlatIndoorWallIsRejectedAsNonCylindrical() {
        var cloud = makeGroundPoints(centerXZ: SIMD2(0, -1.8), radius: 2.0)
        // Flat vertical wall at z = -2.0 with realistic ±8 mm LiDAR noise
        var x: Float = -1.4
        var idx = 0
        while x <= 1.4 {
            var y: Float = 0.05
            while y <= 2.2 {
                let noiseZ = Float(sin(Double(x * 13.0 + y * 9.0)) * 0.008)
                cloud.append(MeasuredPoint(position: SIMD3(x, y, -2.0 + noiseZ), confidence: .high, viewpointIndex: UInt16(idx % 3)))
                idx += 1
                y += 0.04
            }
            x += 0.06
        }

        let cams: [SIMD3<Float>] = [SIMD3(0, 1.3, 0), SIMD3(0.5, 1.3, 0.1), SIMD3(-0.5, 1.3, 0.1)]
        for mode in MeasurementHeightMode.allCases {
            let fit = TrunkFittingEngine.fit(
                points: cloud,
                targetRayOrigin: SIMD3(0, 1.3, 0),
                targetRayDirection: SIMD3(0, 0, -1),
                cameraPositions: cams,
                heightMode: mode
            )
            XCTAssertFalse(fit.isValid, "Flat wall must never be accepted in mode \(mode)")
            XCTAssertEqual(fit.confidencePercent, 0)
            XCTAssertEqual(fit.guidance, .noSuitableTrunkCandidate)
            XCTAssertNil(fit.slice)
        }
    }

    func testIndoorRoomFourWallsAndConcaveCornerAreRejected() {
        // User standing inside a 3.6 m × 3.6 m room (4 walls + floor), scanning toward the front-right 90° corner
        var cloud = makeGroundPoints(centerXZ: SIMD2(0, 0), radius: 2.2, step: 0.16)
        let wallHalf: Float = 1.8
        let ySteps = stride(from: Float(0.05), through: Float(2.2), by: 0.045)
        let posSteps = stride(from: -wallHalf, through: wallHalf, by: 0.08)

        for y in ySteps {
            for s in posSteps {
                // 4 surrounding indoor walls
                cloud.append(MeasuredPoint(position: SIMD3(s, y, -wallHalf), confidence: .high, viewpointIndex: 0))
                cloud.append(MeasuredPoint(position: SIMD3(wallHalf, y, s), confidence: .high, viewpointIndex: 1))
                cloud.append(MeasuredPoint(position: SIMD3(s, y, wallHalf), confidence: .high, viewpointIndex: 2))
                cloud.append(MeasuredPoint(position: SIMD3(-wallHalf, y, s), confidence: .high, viewpointIndex: 3))
            }
        }

        let cams: [SIMD3<Float>] = [
            SIMD3(0.0, 1.3, 0.0),
            SIMD3(0.4, 1.3, -0.3),
            SIMD3(-0.3, 1.3, 0.3),
            SIMD3(-0.4, 1.3, -0.2)
        ]

        // Aim directly into the 90° room corner (+1.8, 1.2, -1.8)
        for mode in MeasurementHeightMode.allCases {
            let fit = TrunkFittingEngine.fit(
                points: cloud,
                targetRayOrigin: SIMD3(0, 1.3, 0),
                targetRayDirection: simd_normalize(SIMD3(1, 0, -1)),
                cameraPositions: cams,
                heightMode: mode
            )
            XCTAssertFalse(fit.isValid, "Indoor 4-wall room corner must never produce a trunk fit in \(mode)")
            XCTAssertEqual(fit.confidencePercent, 0)
            XCTAssertEqual(fit.guidance, .noSuitableTrunkCandidate)
            XCTAssertNil(fit.slice)
        }
    }

    func testExteriorSharp90DegreeWallCornerIsRejected() {
        // Exterior 90° corner of a concrete building/pillar facing camera at (0, 1.3, 0)
        // Apex at (0, y, -1.8), two flat 0.8 m faces angled back at ±45° (convex toward camera!)
        var cloud = makeGroundPoints(centerXZ: SIMD2(0, -2.2), radius: 2.0)
        let cos45 = Float(cos(Double.pi / 4.0))
        var y: Float = 0.05
        while y <= 2.1 {
            var d: Float = 0.0
            while d <= 0.85 {
                // Left face going back-left, right face going back-right
                let leftPt = SIMD3<Float>(-d * cos45, y, -1.8 - d * cos45)
                let rightPt = SIMD3<Float>(d * cos45, y, -1.8 - d * cos45)
                cloud.append(MeasuredPoint(position: leftPt, confidence: .high, viewpointIndex: 0))
                cloud.append(MeasuredPoint(position: rightPt, confidence: .high, viewpointIndex: 1))
                d += 0.04
            }
            y += 0.04
        }

        let fit = TrunkFittingEngine.fit(
            points: cloud,
            targetRayOrigin: SIMD3(0, 1.3, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            cameraPositions: [SIMD3(-0.6, 1.3, -0.2), SIMD3(0.6, 1.3, -0.2)],
            heightMode: .dbh130cm
        )

        XCTAssertFalse(fit.isValid, "Sharp exterior 90° pillar/wall corner must not be accepted as a round trunk")
        XCTAssertEqual(fit.confidencePercent, 0)
        XCTAssertEqual(fit.guidance, .noSuitableTrunkCandidate)
    }

    func testConfidenceScoreScalesWithCoverageAndViewpoints() {
        let base = SIMD3<Float>(0, 0, -2.4)
        let ground = makeGroundPoints(centerXZ: SIMD2(0, -2.4))

        let partialCloud = ground + makeCylinderPoints(
            base: base,
            radiusAtHeight: { _ in 0.45 },
            angleRangeDeg: 20...120,
            viewpointCount: 1
        )
        let fullCloud = ground + makeCylinderPoints(
            base: base,
            radiusAtHeight: { _ in 0.45 },
            angleRangeDeg: 0...360,
            viewpointCount: 5
        )

        let partialFit = TrunkFittingEngine.fit(
            points: partialCloud,
            targetRayOrigin: SIMD3(0, 1.3, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            heightMode: .dbh130cm
        )
        let fullFit = TrunkFittingEngine.fit(
            points: fullCloud,
            targetRayOrigin: SIMD3(0, 1.3, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            heightMode: .dbh130cm
        )

        XCTAssertTrue(partialFit.isValid)
        XCTAssertTrue(fullFit.isValid)
        XCTAssertGreaterThan(partialFit.confidencePercent, 25)
        XCTAssertLessThan(partialFit.confidencePercent, fullFit.confidencePercent)
        XCTAssertGreaterThanOrEqual(fullFit.confidencePercent, 85)
        XCTAssertLessThanOrEqual(fullFit.confidencePercent, 99)
    }

    func testKvillekenPlus10PercentUpperLimitAcceptsGiantAndRejectsOversized() throws {
        // Default upper limit = 4.90 m diameter (Kvilleken ~14 m circ / 4.46 m Ø + 10% -> maxRadius = 2.45 m)
        XCTAssertEqual(TrunkFittingEngine.Config().maxRadiusMeters, 2.45, accuracy: 0.01)

        // 1. Giant Kvilleken-class oak: Ø 460 cm (R = 2.30 m, ~1445 cm circumference) -> ACCEPTED!
        let giantBase = SIMD3<Float>(0, 0, -4.4)
        var giantCloud = makeGroundPoints(centerXZ: SIMD2(0, -2.2), radius: 2.4)
        giantCloud += makeCylinderPoints(
            base: giantBase,
            radiusAtHeight: { _ in 2.30 },
            angleRangeDeg: -65...65, // 130° front sweep around giant oak
            angleStepDeg: 2.5,
            viewpointCount: 4
        )
        let giantFit = TrunkFittingEngine.fit(
            points: giantCloud,
            targetRayOrigin: SIMD3(0, 1.3, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            heightMode: .dbh130cm
        )
        XCTAssertTrue(giantFit.isValid, "Kvilleken-sized giant oak (Ø 460 cm) must be accepted within Kvilleken+10% limit")
        XCTAssertEqual(try XCTUnwrap(giantFit.diameterCm), 460.0, accuracy: 18.0)

        // 2. Oversized cylindrical silo / wall above 4.90 m Ø (R = 2.80 m -> Ø 560 cm) -> REJECTED!
        let siloBase = SIMD3<Float>(0, 0, -4.8)
        var siloCloud = makeGroundPoints(centerXZ: SIMD2(0, -2.2), radius: 2.4)
        siloCloud += makeCylinderPoints(
            base: siloBase,
            radiusAtHeight: { _ in 2.80 },
            angleRangeDeg: -50...50,
            angleStepDeg: 2.5,
            viewpointCount: 4
        )
        let siloFit = TrunkFittingEngine.fit(
            points: siloCloud,
            targetRayOrigin: SIMD3(0, 1.3, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            heightMode: .dbh130cm
        )
        XCTAssertFalse(siloFit.isValid, "Structure wider than Kvilleken + 10% (Ø 490 cm) must be rejected")
    }

    func testLowerDiameterFilterRejectsThinTrunkWhenEnabledAndAllowsWhenDisabled() throws {
        // Default lower filter is 32 cm Ø (-20% from 40 cm SST hollow-tree criterion)
        XCTAssertEqual(TrunkFittingEngine.Config().minFilterDiameterCm, 32.0)

        // Thin birch trunk: Ø 22 cm (R = 0.11 m, ~69 cm circumference)
        let base = SIMD3<Float>(0, 0, -1.8)
        var thinCloud = makeGroundPoints(centerXZ: SIMD2(0, -1.8), radius: 1.8)
        thinCloud += makeCylinderPoints(
            base: base,
            radiusAtHeight: { _ in 0.11 },
            angleRangeDeg: 0...360,
            angleStepDeg: 8.0,
            viewpointCount: 4
        )

        // 1. Default SST -20% filter (32 cm Ø) -> cleanly reports belowMinimumDiameterFilter!
        let filteredFit = TrunkFittingEngine.fit(
            points: thinCloud,
            targetRayOrigin: SIMD3(0, 1.3, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            heightMode: .dbh130cm,
            config: TrunkFittingEngine.Config()
        )
        XCTAssertFalse(filteredFit.isValid)
        XCTAssertEqual(filteredFit.confidencePercent, 0)
        if case .belowMinimumDiameterFilter(let detected, let minD) = filteredFit.guidance {
            XCTAssertEqual(detected, 22, accuracy: 3)
            XCTAssertEqual(minD, 32)
        } else {
            XCTFail("Expected .belowMinimumDiameterFilter, got \(filteredFit.guidance)")
        }

        // 2. Filter disabled (nil) -> freely measures thin trunk!
        let freeFit = TrunkFittingEngine.fit(
            points: thinCloud,
            targetRayOrigin: SIMD3(0, 1.3, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            heightMode: .dbh130cm,
            config: TrunkFittingEngine.Config(minFilterDiameterCm: nil)
        )
        XCTAssertTrue(freeFit.isValid)
        XCTAssertEqual(try XCTUnwrap(freeFit.diameterCm), 22.0, accuracy: 2.0)

        // 3. Custom lower filter (20 cm Ø) -> accepts Ø 22 cm trunk!
        let customFit = TrunkFittingEngine.fit(
            points: thinCloud,
            targetRayOrigin: SIMD3(0, 1.3, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            heightMode: .dbh130cm,
            config: TrunkFittingEngine.Config(minFilterDiameterCm: 20.0)
        )
        XCTAssertTrue(customFit.isValid)
    }

    func testMultiStepWalkAroundMergesViewsIntoSingleUnifiedTrunkAndTracksDistance() throws {
        // Simulate walking 5 steps in a 240° arc around a Ø 100 cm (R = 0.50 m) oak at (0, 0, -2.5),
        // merging each viewpoint's visible surface into ONE unified VoxelPointAccumulator!
        let base = SIMD3<Float>(0, 0, -2.5)
        var acc = VoxelPointAccumulator(voxelSizeMeters: 0.02, maxPoints: 85_000)

        // Add ground around tree
        let vpStart = acc.registerViewpoint(cameraPosition: SIMD3(0, 1.3, -0.3))
        acc.append(makeGroundPoints(centerXZ: SIMD2(0, -2.5), radius: 2.2).map {
            MeasuredPoint(position: $0.position, confidence: .high, viewpointIndex: vpStart)
        })

        // Walk smoothly around in 11 footsteps spanning -110° to +130° (radius 2.2 m from trunk center, ~0.9 m per step)
        let walkAnglesDeg: [Double] = [-110, -86, -62, -38, -14, 10, 34, 58, 82, 106, 130]
        for deg in walkAnglesDeg {
            let rad = Float(deg * .pi / 180.0)
            // Camera at (sin(rad)*2.2, 1.3, -2.5 + cos(rad)*2.2) looking toward trunk center
            let camPos = SIMD3<Float>(sin(rad) * 2.2, 1.3, -2.5 + cos(rad) * 2.2)
            let vp = acc.registerViewpoint(cameraPosition: camPos)

            // Each viewpoint sees ~70° of the trunk facing that camera!
            let facingDeg = deg
            let slicePts = makeCylinderPoints(
                base: base,
                radiusAtHeight: { _ in 0.50 },
                angleRangeDeg: (facingDeg - 35)...(facingDeg + 35),
                angleStepDeg: 4.0,
                viewpointCount: 1
            ).map { MeasuredPoint(position: $0.position, confidence: .high, viewpointIndex: vp) }
            acc.append(slicePts)
        }

        XCTAssertGreaterThanOrEqual(acc.independentViewpointCount, 5)
        XCTAssertGreaterThan(acc.walkedDistanceMeters, 4.0)

        // Even if the user's final camera briefly aims slightly away while stepping,
        // passing the locked trunk anchor keeps the unified scan locked on the tree!
        let lockedAnchor = SIMD3<Float>(0, 1.1, -2.5)
        let finalCam = acc.allViewpointPositions().last!
        let fit = TrunkFittingEngine.fit(
            points: acc.allMeasuredPoints(),
            targetRayOrigin: finalCam,
            targetRayDirection: simd_normalize(SIMD3(0.4, -0.3, -0.8)),
            targetFocusPoint: lockedAnchor,
            cameraPositions: acc.allViewpointPositions(),
            heightMode: .dbh130cm
        )

        XCTAssertTrue(fit.isValid)
        XCTAssertEqual(fit.quality, .high)
        XCTAssertGreaterThanOrEqual(fit.angularCoverageDegrees, 230.0)
        XCTAssertEqual(try XCTUnwrap(fit.diameterCm), 100.0, accuracy: 2.5)
        XCTAssertGreaterThanOrEqual(fit.confidencePercent, 88)
    }

    func testVerticalTrunkWithDenseForegroundFlankingBushesStaysVerticalAndConvex() throws {
        // Synthetic reproduction of real field hedgerow tree:
        // Straight vertical trunk (Ø 116 cm, R = 0.58 m, circ 364.4 cm) at (0, 0, -2.95)
        // flanked on BOTH sides by dense bushes/twigs closer to the camera (z = -1.7..-2.2, y = 0.2..1.3 m),
        // which previously tricked unconstrained RANSAC into fitting a concave U-circle or tilting the axis 20°!
        let base = SIMD3<Float>(0, 0, -2.95)
        var cloud = makeGroundPoints(centerXZ: SIMD2(0, -2.4), radius: 2.4)
        cloud += makeCylinderPoints(
            base: base,
            axis: SIMD3(0, 1, 0),
            radiusAtHeight: { _ in 0.58 },
            heightRange: 0.25...2.60,
            heightStep: 0.03,
            angleRangeDeg: -55...55, // front 110° sweep from camera
            angleStepDeg: 3.0,
            viewpointCount: 3
        )

        // Add dense flanking bushes/twigs on left & right foreground (both medium and some high confidence!)
        for side: Float in [-1.0, 1.0] {
            var y: Float = 0.25
            while y <= 1.25 {
                var z: Float = -2.25
                while z <= -1.70 {
                    let x = side * (0.65 + (z + 2.25) * 0.25)
                    cloud.append(MeasuredPoint(position: SIMD3(x, y, z), confidence: .medium, viewpointIndex: 0))
                    cloud.append(MeasuredPoint(position: SIMD3(x + side * 0.06, y, z), confidence: .high, viewpointIndex: 1))
                    z += 0.07
                }
                y += 0.06
            }
        }

        let cams: [SIMD3<Float>] = [
            SIMD3(0.0, 1.3, 0.0),
            SIMD3(-0.5, 1.3, -0.1),
            SIMD3(0.5, 1.3, -0.1)
        ]

        for mode in MeasurementHeightMode.allCases {
            let fit = TrunkFittingEngine.fit(
                points: cloud,
                targetRayOrigin: cams[0],
                targetRayDirection: SIMD3(0, 0, -1),
                cameraPositions: cams,
                heightMode: mode
            )
            XCTAssertTrue(fit.isValid, "Flanking bushes must NOT cause false concave rejection in \(mode), got \(fit.guidance) (\(fit.rejectionReason ?? ""))")
            XCTAssertLessThan(try XCTUnwrap(fit.stemTiltDegrees), 5.0, "Straight tree with lower bushes must remain nearly vertical!")
            XCTAssertEqual(try XCTUnwrap(fit.diameterCm), 116.0, accuracy: 12.0)
        }
    }

    func testSilhouetteBothPolesAndRORDensityFilterPreventSingleSideInflation() throws {
        // Single-side view (camera standing 2.4 m from center of a Ø 90 cm / R = 0.45 m trunk):
        // Both left & right bark poles visible (~105° front arc) PLUS sparse floating twigs sticking out 25 cm to the sides!
        // ROR strips the sparse twigs and the silhouette tangent bound prevents diameter inflation outside the bark outline!
        let base = SIMD3<Float>(0, 0, -2.4)
        var cloud = makeGroundPoints(centerXZ: SIMD2(0, -2.4), radius: 2.0)
        cloud += makeCylinderPoints(
            base: base,
            radiusAtHeight: { _ in 0.45 },
            heightRange: 0.25...2.20,
            heightStep: 0.02,
            angleRangeDeg: -52...52, // front 104° arc showing both silhouette poles
            angleStepDeg: 2.0,
            radialNoise: { h, rad in 0.012 * sin(h * 11.0 + rad * 5.0) },
            viewpointCount: 2
        )

        // Add sparse floating twigs / flying pixels outside the bark outline (±0.65 m laterally)
        for i in 0..<45 {
            let side: Float = (i % 2 == 0) ? 1.0 : -1.0
            let y: Float = 0.4 + Float(i % 15) * 0.11
            let x: Float = side * (0.58 + Float(i % 4) * 0.07)
            let z: Float = -2.2 + Float((i / 4) % 4) * 0.09
            cloud.append(MeasuredPoint(position: SIMD3(x, y, z), confidence: .high, viewpointIndex: 0))
        }

        let fit = TrunkFittingEngine.fit(
            points: cloud,
            targetRayOrigin: SIMD3(0, 1.3, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            cameraPositions: [SIMD3(0, 1.3, 0), SIMD3(0.25, 1.3, 0)],
            heightMode: .dbh130cm
        )

        XCTAssertTrue(fit.isValid)
        XCTAssertEqual(try XCTUnwrap(fit.diameterCm), 90.0, accuracy: 8.0)
        XCTAssertLessThan(try XCTUnwrap(fit.stemTiltDegrees), 4.0)
    }

    func testStraightOnSingleViewpoint60DegWorksWithoutWalkingAround() throws {
        // Pure stationary straight-on view (1 viewpoint, realistic grazing dropoff ±55° = 110° front arc)
        // of a Ø 96 cm (R = 0.48 m) trunk at 2.5 m distance -> BOTH open-air silhouette poles visible -> MUST succeed accurately!
        let base = SIMD3<Float>(0, 0, -2.5)
        var cloud = makeGroundPoints(centerXZ: SIMD2(0, -2.5), radius: 2.0)
        cloud += makeCylinderPoints(
            base: base,
            radiusAtHeight: { _ in 0.48 },
            heightRange: 0.25...2.20,
            heightStep: 0.02,
            angleRangeDeg: -55...55,
            angleStepDeg: 2.0,
            viewpointCount: 1
        )

        let fit = TrunkFittingEngine.fit(
            points: cloud,
            targetRayOrigin: SIMD3(0, 1.3, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            cameraPositions: [SIMD3(0, 1.3, 0)],
            heightMode: .dbh130cm
        )

        XCTAssertTrue(fit.isValid, "Straight-on single-viewpoint scan with both silhouette poles must work without walking around!")
        XCTAssertEqual(try XCTUnwrap(fit.diameterCm), 96.0, accuracy: 8.0)
    }

    func testStraightOnThinTrunkWithCometTailsAndDepthJitterDoesNotBalloonIntoEmptySky() throws {
        // Reproduces real iPhone 16 Pro field scan `142546` (Ø 38 cm trunk at 2.45 m):
        // - Front bark has ±3.5 cm LiDAR depth noise (slab thickness ~7 cm)
        // - Both left & right silhouette edges have 45 cm rear depth-bleed "comet tails" shooting straight along -Z!
        // Build 21 MUST strip the comet tails, lock inside the open-air silhouette, stay centered on the bark (|centerX| < 5 cm),
        // and measure Ø 38 cm ± 6 cm (NEVER ballooning to Ø 66 cm into empty sky!).
        let base = SIMD3<Float>(0, 0, -2.45)
        let trueR = 0.19 // Ø 38 cm
        var cloud = makeGroundPoints(centerXZ: SIMD2(0, -2.45), radius: 2.0)
        cloud += makeCylinderPoints(
            base: base,
            radiusAtHeight: { _ in trueR },
            heightRange: 0.20...2.20,
            heightStep: 0.02,
            angleRangeDeg: -65...65,
            angleStepDeg: 2.5,
            radialNoise: { h, rad in 0.03 * sin(h * 19.0 + rad * 7.0) },
            viewpointCount: 1
        )
        // Inject heavy 45 cm rear depth-bleed comet tails on BOTH left (-x) and right (+x) edges!
        var h: Float = 0.25
        while h <= 2.15 {
            var tailZ: Float = 0.06
            while tailZ <= 0.45 {
                cloud.append(MeasuredPoint(position: SIMD3(-Float(trueR) * 0.92, h, -2.45 - tailZ), confidence: .high, viewpointIndex: 0))
                cloud.append(MeasuredPoint(position: SIMD3(Float(trueR) * 0.92, h, -2.45 - tailZ), confidence: .high, viewpointIndex: 0))
                cloud.append(MeasuredPoint(position: SIMD3(Float(trueR) * 0.98, h, -2.45 - tailZ), confidence: .high, viewpointIndex: 0))
                tailZ += 0.035
            }
            h += 0.03
        }

        let fit = TrunkFittingEngine.fit(
            points: cloud,
            targetRayOrigin: SIMD3(0, 1.3, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            cameraPositions: [SIMD3(0, 1.3, 0)],
            heightMode: .dbh130cm
        )

        XCTAssertTrue(fit.isValid, "Thin Ø 38 cm trunk straight-on with comet tails must still fit validly")
        let diam = try XCTUnwrap(fit.diameterCm)
        XCTAssertEqual(diam, 38.0, accuracy: 6.0, "Free-space silhouette + comet-tail stripping must keep Ø near 38 cm, not balloon into empty sky! Got \(diam)")
        let stemBase = try XCTUnwrap(fit.stemBaseWorld)
        XCTAssertLessThan(abs(stemBase.x), 0.06, "Cylinder center must stay centered on bark, not drift sideways into empty air!")
    }

    // MARK: - Stage C: Uncompressed LAS 1.2 Round-Trip & Session Cache Lifecycle

    func testLAS12WriterRoundTripPreservesExactCountAndMillimeterCoordinates() throws {
        let measured = [
            MeasuredPoint(position: SIMD3(0.123, 1.456, -2.789), confidence: .high, viewpointIndex: 0),
            MeasuredPoint(position: SIMD3(-1.250, 0.012, -3.401), confidence: .medium, viewpointIndex: 1),
            MeasuredPoint(position: SIMD3(2.999, 2.100, -1.005), confidence: .high, viewpointIndex: 2)
        ]

        let lasData = try LASWriter.encode(points: measured)
        XCTAssertEqual(lasData.count, LASWriter.headerSize + measured.count * LASWriter.pointRecordLength)

        let parsed = try LASReader.decode(lasData)
        XCTAssertEqual(parsed.versionMajor, 1)
        XCTAssertEqual(parsed.versionMinor, 2)
        XCTAssertEqual(parsed.pointFormat, 0)
        XCTAssertEqual(parsed.pointRecordLength, 20)
        XCTAssertEqual(parsed.declaredPointCount, measured.count)
        XCTAssertEqual(parsed.points.count, measured.count)

        for (src, dst) in zip(measured, parsed.points) {
            XCTAssertEqual(dst.x, Double(src.position.x), accuracy: 0.0011)
            XCTAssertEqual(dst.y, Double(src.position.y), accuracy: 0.0011)
            XCTAssertEqual(dst.z, Double(src.position.z), accuracy: 0.0011)
        }
    }

    func testLAS12Format2RoundTripPreservesRGBAndASPRSClassification() throws {
        let measured = [
            MeasuredPoint(position: SIMD3(0.10, 1.30, -2.10), confidence: .high, viewpointIndex: 0, red: 96, green: 84, blue: 62, hasColor: true, classification: .stem),
            MeasuredPoint(position: SIMD3(0.45, 0.01, -2.00), confidence: .high, viewpointIndex: 0, red: 118, green: 102, blue: 70, hasColor: true, classification: .ground),
            MeasuredPoint(position: SIMD3(1.10, 0.85, -1.60), confidence: .medium, viewpointIndex: 1, red: 45, green: 110, blue: 38, hasColor: true, classification: .lowVegetation)
        ]

        let lasData = try LASWriter.encode(points: measured)
        XCTAssertEqual(lasData.count, LASWriter.headerSize + measured.count * LASWriter.pointRecordLengthFormat2)

        let parsed = try LASReader.decode(lasData)
        XCTAssertEqual(parsed.versionMajor, 1)
        XCTAssertEqual(parsed.versionMinor, 2)
        XCTAssertEqual(parsed.pointFormat, 2)
        XCTAssertEqual(parsed.pointRecordLength, 26)
        XCTAssertEqual(parsed.classifications, [5, 2, 3])
        let colors = try XCTUnwrap(parsed.colorsRGB16)
        XCTAssertEqual(colors.count, 3)
        XCTAssertEqual(colors[0], SIMD3<UInt16>(96 * 257, 84 * 257, 62 * 257))
        XCTAssertEqual(colors[1], SIMD3<UInt16>(118 * 257, 102 * 257, 70 * 257))
        XCTAssertEqual(colors[2], SIMD3<UInt16>(45 * 257, 110 * 257, 38 * 257))
    }

    func testPointClassificationSeparatesStemGroundAndSurroundingShrubs() throws {
        let base = SIMD3<Float>(0, 0, -2.5)
        var cloud = makeGroundPoints(centerXZ: SIMD2(0, -2.5), radius: 2.0)
        cloud += makeCylinderPoints(
            base: base,
            radiusAtHeight: { _ in 0.45 },
            heightRange: 0.20...2.20,
            heightStep: 0.03,
            angleRangeDeg: -75...75,
            angleStepDeg: 4.0,
            viewpointCount: 2
        )
        // Add a nearby bush point and a distant background point
        let bushPt = MeasuredPoint(position: SIMD3(1.15, 0.90, -2.0), confidence: .medium, viewpointIndex: 0, red: 50, green: 120, blue: 40, hasColor: true)
        let bgPt = MeasuredPoint(position: SIMD3(3.20, 1.50, -3.5), confidence: .medium, viewpointIndex: 0, red: 180, green: 190, blue: 200, hasColor: true)
        cloud.append(bushPt)
        cloud.append(bgPt)

        let fit = TrunkFittingEngine.fit(
            points: cloud,
            targetRayOrigin: SIMD3(0, 1.3, 0),
            targetRayDirection: SIMD3(0, 0, -1),
            cameraPositions: [SIMD3(-0.3, 1.3, 0), SIMD3(0.3, 1.3, 0)],
            heightMode: .dbh130cm
        )
        XCTAssertTrue(fit.isValid)

        let classified = TrunkFittingEngine.classifyPoints(cloud, using: fit)
        XCTAssertEqual(classified.count, cloud.count)

        let stemCount = classified.filter { $0.classification == .stem }.count
        let groundCount = classified.filter { $0.classification == .ground }.count
        XCTAssertGreaterThan(stemCount, 500)
        XCTAssertGreaterThan(groundCount, 200)
        XCTAssertEqual(classified[classified.count - 2].classification, .lowVegetation)
        XCTAssertEqual(classified[classified.count - 1].classification, .unclassified)
        // RGB color must be preserved verbatim
        XCTAssertEqual(classified[classified.count - 2].green, 120)
        XCTAssertTrue(classified[classified.count - 2].hasColor)
    }

    func testSessionCacheSweepsOrphanedCachesWhilePreservingUserExportedLAS() async throws {
        let tempBase = FileManager.default.temporaryDirectory.appendingPathComponent("rst-lidar-cache-test-\(UUID().uuidString)")
        let userExportDir = FileManager.default.temporaryDirectory.appendingPathComponent("rst-user-export-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: tempBase)
            try? FileManager.default.removeItem(at: userExportDir)
        }
        try FileManager.default.createDirectory(at: userExportDir, withIntermediateDirectories: true)

        let pts = [MeasuredPoint(position: SIMD3(0.5, 1.3, -2.0), confidence: .high, viewpointIndex: 0)]

        // Previous crashed session left working cache behind
        let crashedSession = ScanSessionCache(baseDirectory: tempBase, sessionID: UUID())
        let orphanLAS = try await crashedSession.writeWorkingLAS(points: pts, filename: "orphan.las")
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanLAS.path))

        // User explicitly exported a LAS file to their own directory
        let userExportURL = userExportDir.appendingPathComponent("oak_scan.las")
        try FileManager.default.copyItem(at: orphanLAS, to: userExportURL)

        // New app launch sweeps orphaned temp caches
        let newSession = ScanSessionCache(baseDirectory: tempBase, sessionID: UUID())
        let activeLAS = try await newSession.writeWorkingLAS(points: pts, filename: "active.las")
        await newSession.sweepOrphanedCachesOnLaunch()

        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanLAS.path), "Orphaned temp scan cache must be swept on launch")
        XCTAssertTrue(FileManager.default.fileExists(atPath: activeLAS.path), "Active session cache stays intact")
        XCTAssertTrue(FileManager.default.fileExists(atPath: userExportURL.path), "User-exported LAS must survive cleanup")

        // Cancelled / closed session clears active temp cache without touching user export
        await newSession.clearCurrentSession()
        XCTAssertFalse(FileManager.default.fileExists(atPath: activeLAS.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: userExportURL.path))
    }
}
