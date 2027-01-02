import Foundation
import simd

public enum LASExportError: Error, Equatable, Sendable {
    case emptyPointCloud
    case invalidHeader
    case truncatedData
}

/// Interoperable uncompressed ASPRS LAS 1.2 writer:
/// - **Point Data Record Format 2 (26 bytes/point)** whenever measured camera RGB is present (stores real 16-bit RGB + ASPRS classification).
/// - **Point Data Record Format 0 (20 bytes/point)** when no RGB was captured (never fabricates fake colors!).
///
/// Guarantees per Issue #8:
/// - Writes **ONLY actual measured LiDAR points** (never virtual cylinder or inferred arcs).
/// - Uses metric X/Y/Z in the local ARKit scan frame with 1 mm (`0.001 m`) quantization.
/// - Does NOT invent a CRS, GNSS georeference, return numbers, or intensity.
public enum LASWriter {
    public static let headerSize: Int = 227
    public static let pointRecordLength: Int = 20
    public static let pointRecordLengthFormat2: Int = 26
    public static let defaultScale: Double = 0.001 // 1 mm precision

    /// Optional field telemetry captured alongside a LiDAR scan for tape-measure calibration & tree pairing.
    public struct FieldTelemetry: Codable, Equatable, Sendable {
        public let latitude: Double?
        public let longitude: Double?
        public let gpsAccuracyMeters: Double?
        public let cameraAzimuthDegrees: Double?
        public let cameraDistanceToTrunkMeters: Double?
        public let rgbSilhouetteDiameterCm: Double?
        public let rgbSilhouetteConfidence: Double?
        public let rgbEdgeSpanDegrees: Double?

        public init(
            latitude: Double? = nil,
            longitude: Double? = nil,
            gpsAccuracyMeters: Double? = nil,
            cameraAzimuthDegrees: Double? = nil,
            cameraDistanceToTrunkMeters: Double? = nil,
            rgbSilhouetteDiameterCm: Double? = nil,
            rgbSilhouetteConfidence: Double? = nil,
            rgbEdgeSpanDegrees: Double? = nil
        ) {
            self.latitude = latitude
            self.longitude = longitude
            self.gpsAccuracyMeters = gpsAccuracyMeters
            self.cameraAzimuthDegrees = cameraAzimuthDegrees
            self.cameraDistanceToTrunkMeters = cameraDistanceToTrunkMeters
            self.rgbSilhouetteDiameterCm = rgbSilhouetteDiameterCm
            self.rgbSilhouetteConfidence = rgbSilhouetteConfidence
            self.rgbEdgeSpanDegrees = rgbEdgeSpanDegrees
        }
    }

    public struct MeasurementMetadata: Codable, Equatable, Sendable {
        public let coordinateFrame: String
        public let units: String
        public let pointCount: Int
        public let capturedAtISO8601: String
        public let heightMode: String
        public let actualMeasurementHeightMeters: Double?
        public let diameterCm: Double?
        public let circumferenceCm: Double?
        public let observedArcLengthCm: Double?
        public let uncertaintyCm: Double?
        public let quality: String
        public let confidencePercent: Int
        public let angularCoverageDegrees: Double
        public let residualRMSCm: Double?
        public let stemTiltDegrees: Double?
        public let isIrregularCrossSection: Bool
        public let latitude: Double?
        public let longitude: Double?
        public let gpsAccuracyMeters: Double?
        public let cameraAzimuthDegrees: Double?
        public let cameraDistanceToTrunkMeters: Double?
        public let rgbSilhouetteDiameterCm: Double?
        public let rgbSilhouetteConfidence: Double?
        public let rgbEdgeSpanDegrees: Double?
        public let note: String

        public init(
            fit: TrunkFitResult,
            pointCount: Int,
            telemetry: FieldTelemetry? = nil,
            capturedAt: Date = Date()
        ) {
            let iso = ISO8601DateFormatter()
            self.coordinateFrame = "Local ARKit metric world frame (meters, Y-up, NOT georeferenced / no CRS)"
            self.units = "meters (LAS X/Y/Z), centimetres (diameter/circumference)"
            self.pointCount = pointCount
            self.capturedAtISO8601 = iso.string(from: capturedAt)
            self.heightMode = fit.heightMode.rawValue
            self.actualMeasurementHeightMeters = fit.actualMeasurementHeightMeters
            self.diameterCm = fit.diameterCm
            self.circumferenceCm = fit.circumferenceCm
            self.observedArcLengthCm = fit.observedArcLengthCm
            self.uncertaintyCm = fit.uncertaintyCm
            self.quality = fit.quality.rawValue
            self.confidencePercent = fit.confidencePercent
            self.angularCoverageDegrees = fit.angularCoverageDegrees
            self.residualRMSCm = fit.residualRMSCm
            self.stemTiltDegrees = fit.stemTiltDegrees
            self.isIrregularCrossSection = fit.isIrregularCrossSection
            self.latitude = telemetry?.latitude
            self.longitude = telemetry?.longitude
            self.gpsAccuracyMeters = telemetry?.gpsAccuracyMeters
            self.cameraAzimuthDegrees = telemetry?.cameraAzimuthDegrees
            self.cameraDistanceToTrunkMeters = telemetry?.cameraDistanceToTrunkMeters
            self.rgbSilhouetteDiameterCm = telemetry?.rgbSilhouetteDiameterCm
            self.rgbSilhouetteConfidence = telemetry?.rgbSilhouetteConfidence
            self.rgbEdgeSpanDegrees = telemetry?.rgbEdgeSpanDegrees
            self.note = "Actual measured LiDAR points only. Fitted cylinder and mathematically inferred arcs are excluded."
        }
    }

    public static func encode(points: [MeasuredPoint], scale: Double = defaultScale, creationDate: Date = Date()) throws -> Data {
        guard !points.isEmpty else { throw LASExportError.emptyPointCloud }

        var minX = Double.greatestFiniteMagnitude, maxX = -Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude, maxY = -Double.greatestFiniteMagnitude
        var minZ = Double.greatestFiniteMagnitude, maxZ = -Double.greatestFiniteMagnitude

        for pt in points {
            let x = Double(pt.position.x)
            let y = Double(pt.position.y)
            let z = Double(pt.position.z)
            if x < minX { minX = x }; if x > maxX { maxX = x }
            if y < minY { minY = y }; if y > maxY { maxY = y }
            if z < minZ { minZ = z }; if z > maxZ { maxZ = z }
        }

        let offsetX = minX.rounded(.down)
        let offsetY = minY.rounded(.down)
        let offsetZ = minZ.rounded(.down)

        let cal = Calendar(identifier: .gregorian)
        let dayOfYear = UInt16(cal.ordinality(of: .day, in: .year, for: creationDate) ?? 1)
        let year = UInt16(cal.component(.year, from: creationDate))

        let useRGBFormat2 = points.contains(where: \.hasColor)
        let formatID: UInt8 = useRGBFormat2 ? 2 : 0
        let recordLen: Int = useRGBFormat2 ? pointRecordLengthFormat2 : pointRecordLength

        var data = Data()
        data.reserveCapacity(headerSize + points.count * recordLen)

        // 0..3: File Signature ("LASF")
        data.append(contentsOf: [0x4C, 0x41, 0x53, 0x46])
        // 4..5: File Source ID (0)
        data.appendLE(UInt16(0))
        // 6..7: Global Encoding (0)
        data.appendLE(UInt16(0))
        // 8..23: Project ID GUID (16 zero bytes — local scan)
        data.append(contentsOf: Array(repeating: UInt8(0), count: 16))
        // 24: Version Major (1), 25: Version Minor (2)
        data.append(UInt8(1))
        data.append(UInt8(2))
        // 26..57: System Identifier (32 bytes ASCII)
        data.appendFixedASCII("SkyddsvardaTrad LocalFrame", length: 32)
        // 58..89: Generating Software (32 bytes ASCII)
        data.appendFixedASCII("Perun SkyddsvardaTrad iOS", length: 32)
        // 90..91: File Creation Day of Year
        data.appendLE(dayOfYear)
        // 92..93: File Creation Year
        data.appendLE(year)
        // 94..95: Header Size (227)
        data.appendLE(UInt16(headerSize))
        // 96..99: Offset to point data (227, no VLRs — no invented CRS!)
        data.appendLE(UInt32(headerSize))
        // 100..103: Number of Variable Length Records (0)
        data.appendLE(UInt32(0))
        // 104: Point Data Format ID (2 = XYZ + Classification + 16-bit RGB when camera RGB is measured; 0 otherwise)
        data.append(formatID)
        // 105..106: Point Data Record Length (26 bytes for Format 2, 20 bytes for Format 0)
        data.appendLE(UInt16(recordLen))
        // 107..110: Legacy Number of point records
        data.appendLE(UInt32(points.count))
        // 111..130: Legacy Number of points by return (5 × UInt32 = 20 zero bytes; do NOT invent returns!)
        for _ in 0..<5 { data.appendLE(UInt32(0)) }
        // 131..154: X, Y, Z Scale Factors
        data.appendLE(scale)
        data.appendLE(scale)
        data.appendLE(scale)
        // 155..178: X, Y, Z Offsets
        data.appendLE(offsetX)
        data.appendLE(offsetY)
        data.appendLE(offsetZ)
        // 179..226: Max X, Min X, Max Y, Min Y, Max Z, Min Z
        data.appendLE(maxX)
        data.appendLE(minX)
        data.appendLE(maxY)
        data.appendLE(minY)
        data.appendLE(maxZ)
        data.appendLE(minZ)

        precondition(data.count == headerSize, "LAS 1.2 header must be exactly 227 bytes")

        // Point Data Records (Format 0: 20 bytes, or Format 2: 26 bytes with 16-bit RGB)
        for pt in points {
            let ix = Int32(((Double(pt.position.x) - offsetX) / scale).rounded())
            let iy = Int32(((Double(pt.position.y) - offsetY) / scale).rounded())
            let iz = Int32(((Double(pt.position.z) - offsetZ) / scale).rounded())
            data.appendLE(ix)
            data.appendLE(iy)
            data.appendLE(iz)
            // Intensity (2B=0), Return/Flags (1B=0), Classification (1B=ASPRS code), Scan Angle (1B=0), User Data (1B=0), Point Source ID (2B=0)
            data.append(contentsOf: [0, 0, 0, pt.classification.rawValue, 0, 0, 0, 0])
            if useRGBFormat2 {
                // ASPRS LAS standard 16-bit RGB scaling (0..255 -> 0..65535 via * 257)
                data.appendLE(UInt16(pt.red) * 257)
                data.appendLE(UInt16(pt.green) * 257)
                data.appendLE(UInt16(pt.blue) * 257)
            }
        }

        return data
    }

    public static func encodeMetadataJSON(
        fit: TrunkFitResult,
        pointCount: Int,
        telemetry: FieldTelemetry? = nil,
        capturedAt: Date = Date()
    ) throws -> Data {
        let meta = MeasurementMetadata(fit: fit, pointCount: pointCount, telemetry: telemetry, capturedAt: capturedAt)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(meta)
    }
}

/// Independent minimal LAS 1.2 Format 0 & Format 2 reader for automated Stage C round-trip verification.
public enum LASReader {
    public struct ParsedLAS: Equatable, Sendable {
        public let versionMajor: UInt8
        public let versionMinor: UInt8
        public let pointFormat: UInt8
        public let pointRecordLength: UInt16
        public let declaredPointCount: Int
        public let scale: SIMD3<Double>
        public let offset: SIMD3<Double>
        public let minBounds: SIMD3<Double>
        public let maxBounds: SIMD3<Double>
        public let points: [SIMD3<Double>]
        public let classifications: [UInt8]
        public let colorsRGB16: [SIMD3<UInt16>]?
    }

    public static func decode(_ data: Data) throws -> ParsedLAS {
        guard data.count >= LASWriter.headerSize else { throw LASExportError.truncatedData }
        guard data[0] == 0x4C, data[1] == 0x41, data[2] == 0x53, data[3] == 0x46 else {
            throw LASExportError.invalidHeader
        }
        let major = data[24]
        let minor = data[25]
        let offsetToPoints = Int(data.readUInt32LE(at: 96))
        let format = data[104]
        let recLen = data.readUInt16LE(at: 105)
        let count = Int(data.readUInt32LE(at: 107))

        let sx = data.readDoubleLE(at: 131)
        let sy = data.readDoubleLE(at: 139)
        let sz = data.readDoubleLE(at: 147)
        let ox = data.readDoubleLE(at: 155)
        let oy = data.readDoubleLE(at: 163)
        let oz = data.readDoubleLE(at: 171)

        let maxX = data.readDoubleLE(at: 179)
        let minX = data.readDoubleLE(at: 187)
        let maxY = data.readDoubleLE(at: 195)
        let minY = data.readDoubleLE(at: 203)
        let maxZ = data.readDoubleLE(at: 211)
        let minZ = data.readDoubleLE(at: 219)

        guard offsetToPoints >= LASWriter.headerSize,
              Int(recLen) >= 12,
              data.count >= offsetToPoints + count * Int(recLen) else {
            throw LASExportError.truncatedData
        }

        var pts: [SIMD3<Double>] = []
        pts.reserveCapacity(count)
        var classes: [UInt8] = []
        classes.reserveCapacity(count)
        let hasRGB = (format == 2 && recLen >= 26)
        var colors: [SIMD3<UInt16>] = []
        if hasRGB { colors.reserveCapacity(count) }

        for i in 0..<count {
            let base = offsetToPoints + i * Int(recLen)
            let ix = Double(data.readInt32LE(at: base))
            let iy = Double(data.readInt32LE(at: base + 4))
            let iz = Double(data.readInt32LE(at: base + 8))
            pts.append(SIMD3<Double>(ix * sx + ox, iy * sy + oy, iz * sz + oz))
            classes.append(Int(recLen) >= 16 ? data[base + 15] : 0)
            if hasRGB {
                let r = data.readUInt16LE(at: base + 20)
                let g = data.readUInt16LE(at: base + 22)
                let b = data.readUInt16LE(at: base + 24)
                colors.append(SIMD3<UInt16>(r, g, b))
            }
        }

        return ParsedLAS(
            versionMajor: major,
            versionMinor: minor,
            pointFormat: format,
            pointRecordLength: recLen,
            declaredPointCount: count,
            scale: SIMD3<Double>(sx, sy, sz),
            offset: SIMD3<Double>(ox, oy, oz),
            minBounds: SIMD3<Double>(minX, minY, minZ),
            maxBounds: SIMD3<Double>(maxX, maxY, maxZ),
            points: pts,
            classifications: classes,
            colorsRGB16: hasRGB ? colors : nil
        )
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
    mutating func appendLE(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
    mutating func appendLE(_ value: Int32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
    mutating func appendLE(_ value: Double) {
        var bits = value.bitPattern.littleEndian
        Swift.withUnsafeBytes(of: &bits) { append(contentsOf: $0) }
    }
    mutating func appendFixedASCII(_ text: String, length: Int) {
        let bytes = Array(text.utf8.prefix(length))
        append(contentsOf: bytes)
        if bytes.count < length {
            append(contentsOf: Array(repeating: UInt8(0), count: length - bytes.count))
        }
    }
    func readUInt16LE(at offset: Int) -> UInt16 {
        var v: UInt16 = 0
        _ = Swift.withUnsafeMutableBytes(of: &v) { copyBytes(to: $0, from: offset..<(offset + 2)) }
        return UInt16(littleEndian: v)
    }
    func readUInt32LE(at offset: Int) -> UInt32 {
        var v: UInt32 = 0
        _ = Swift.withUnsafeMutableBytes(of: &v) { copyBytes(to: $0, from: offset..<(offset + 4)) }
        return UInt32(littleEndian: v)
    }
    func readInt32LE(at offset: Int) -> Int32 {
        var v: Int32 = 0
        _ = Swift.withUnsafeMutableBytes(of: &v) { copyBytes(to: $0, from: offset..<(offset + 4)) }
        return Int32(littleEndian: v)
    }
    func readDoubleLE(at offset: Int) -> Double {
        var bits: UInt64 = 0
        _ = Swift.withUnsafeMutableBytes(of: &bits) { copyBytes(to: $0, from: offset..<(offset + 8)) }
        return Double(bitPattern: UInt64(littleEndian: bits))
    }
}
