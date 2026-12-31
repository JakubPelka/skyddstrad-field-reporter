import Foundation

/// Artportalen "Projekt: Skyddsvärda träd" (Version 1.2) TSV, XLSX, and GeoJSON exporter.
///
/// Uses the exact 50 column headers from `docs/ap2_template_treeproject.xlsx` AND the
/// Artportalen-verified formatting rules:
/// - Default coordinate system: WGS84 with Swedish decimal comma (`,`) in TSV copy/paste
///   and POSIX `.` in OOXML `<v>` numeric cells; also supports SWEREF 99 TM and RT90.
/// - Pure numeric `Noggrannhet` (no `" m"` suffix).
/// - Clean `Lokalnamn` with SOS WFS province suffixes (`", Hl"`, etc.) stripped, ≤ 75 chars.
/// - Never publishes directly to Artportalen.
public enum RSTExporter {
    public static let observationHeaders: [String] = [
        "Artnamn",
        "Antal",
        "Kön",
        "Lokalnamn",
        "Ost",
        "Nord",
        "Noggrannhet",
        "Startdatum",
        "Publik kommentar",
        "Intressant kommentar",
        "Privat kommentar",
        "Ej återfunnen",
        "Andrahand",
        "Osäker artbestämning",
        "Ospontan",
        "Art som substrat",
        "Art som substrat beskrivning",
        "Med-observatör",
        "Med-observatör",
        "Med-observatör",
        "Med-observatör",
        "Med-observatör",
        "Med-observatör",
        "Med-observatör",
        "Med-observatör",
        "Med-observatör",
        "Med-observatör",
        "Trädstatus",
        "Vitalitet levande träd (%)",
        "Stamomkrets (cm)",
        "Hålstadium",
        "Specificering av hål",
        "Mulmvolym",
        "Åtgärdsbehov",
        "Karaktärsdrag 1",
        "Karaktärsdrag 2",
        "Karaktärsdrag 3",
        "Grendiameter på hamlingsträd",
        "Vedartad vegetation buskar under kronan",
        "Vedartad veg. sly och ungträd under kronan",
        "Vedartad veg., lövträd och tall under kronan",
        "Vedartad veg., gran under kronan",
        "Vedartad vegetation buskar utanför kronan",
        "Vedartad veg., sly och ungträd utanför kronan",
        "Vedartad veg., lövträd och tall utanför kronan",
        "Vedartad veg., gran utanför kronan",
        "Omgivning 1",
        "Omgivning 2",
        "Omgivning 3",
        "Pågående markanvändning"
    ]

    /// Compact TSV column set for Copy & Paste into Artportalen ImportSighting
    /// (always includes the exact Artportalen header names so columns map automatically
    /// when "Projekt: Skyddsvärda träd" is selected under the paste box!).
    public static func exportTSV(
        _ drafts: [TreeDraft],
        coordinateSystem: TreeCoordinateSystem = .wgs84,
        includeHeaders: Bool = true
    ) -> String {
        var lines: [String] = []
        if includeHeaders {
            lines.append(observationHeaders.joined(separator: "\t"))
        }
        for draft in drafts {
            let row = rowValues(for: draft, coordinateSystem: coordinateSystem, useSwedishDecimalComma: true)
                .map {
                    $0.replacingOccurrences(of: "\t", with: " ")
                        .replacingOccurrences(of: "\n", with: " ")
                        .replacingOccurrences(of: "\r", with: " ")
                }
            lines.append(row.joined(separator: "\t"))
        }
        return lines.joined(separator: "\n")
    }

    public static func exportXLSX(
        _ drafts: [TreeDraft],
        coordinateSystem: TreeCoordinateSystem = .wgs84,
        formValues: TreeFormValues = .fallback
    ) -> Data {
        var topRow = Array(repeating: "", count: observationHeaders.count)
        topRow[3] = "Projekt: Skyddsvärda träd"
        topRow[6] = "Version 1.2"
        topRow[27] = "Projektparametrar"

        let obsRows = [topRow, observationHeaders] + drafts.map {
            rowValues(for: $0, coordinateSystem: coordinateSystem, useSwedishDecimalComma: false)
        }

        let paramHeaders = [
            "Trädstatus",
            "Hålstadium",
            "Specificering av hål",
            "Mulmvolym",
            "Åtgärdsbehov",
            "Karaktärsdrag",
            "Vedväxter och täckningsgrad",
            "Omgivning",
            "Pågående markanvändning"
        ]
        let paramColumns: [[String]] = [
            formValues.treeStatus.map(\.value),
            formValues.hollowStage.map(\.value),
            formValues.holeSpecification.map(\.value),
            formValues.mulmVolume.map(\.value),
            formValues.managementNeed.map(\.value),
            formValues.characteristics.map(\.value),
            formValues.vegetationCoverage.map(\.value),
            formValues.surrounding.map(\.value),
            formValues.landUse.map(\.value)
        ]
        let maxParamRows = paramColumns.map(\.count).max() ?? 0
        var paramRows: [[String]] = [paramHeaders]
        for i in 0..<maxParamRows {
            paramRows.append(paramColumns.map { i < $0.count ? $0[i] : "" })
        }

        return SimpleXLSXWriter.buildWorkbook(sheets: [
            .init(name: "Observationer", rows: obsRows, headerRowIndices: [1]),
            .init(name: "Parametrar", rows: paramRows, headerRowIndices: [0])
        ])
    }

    public static func exportGeoJSON(_ drafts: [TreeDraft]) throws -> Data {
        let features: [[String: Any]] = drafts.compactMap { d in
            guard let lat = d.latitude, let lon = d.longitude else { return nil }
            return [
                "type": "Feature",
                "geometry": [
                    "type": "Point",
                    "coordinates": [lon, lat]
                ],
                "properties": [
                    "id": d.id.uuidString,
                    "artnamn": d.species,
                    "vetenskapligt_namn": d.scientificName,
                    "lokalnamn": RSTLocalityService.stripProvinceSuffix(d.localName),
                    "noggrannhet_m": d.coordinateAccuracyMeters.map { Int($0.rounded()) } ?? 0,
                    "startdatum": d.observationDate,
                    "stamomkrets_cm": d.stemCircumferenceCm ?? 0,
                    "tradstatus": d.treeStatus,
                    "vitalitet_pct": d.vitalityPercent ?? 0,
                    "halstadium": d.hollowStage,
                    "atgardsbehov": d.managementNeed,
                    "publik_kommentar": d.publicComment,
                    "photo_count": d.photoFilenames.count,
                    "photo_files": d.photoFilenames
                ]
            ]
        }
        let collection: [String: Any] = [
            "type": "FeatureCollection",
            "features": features
        ]
        return try JSONSerialization.data(withJSONObject: collection, options: [.prettyPrinted, .sortedKeys])
    }

    public static func rowValues(
        for draft: TreeDraft,
        coordinateSystem: TreeCoordinateSystem,
        useSwedishDecimalComma: Bool
    ) -> [String] {
        var row = Array(repeating: "", count: observationHeaders.count)

        let cleanLocality = String(RSTLocalityService.stripProvinceSuffix(draft.localName).prefix(75))

        let ostText: String
        let nordText: String
        if let lat = draft.latitude, let lon = draft.longitude {
            switch coordinateSystem {
            case .wgs84:
                let rawOst = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), lon)
                let rawNord = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), lat)
                ostText = useSwedishDecimalComma ? rawOst.replacingOccurrences(of: ".", with: ",") : rawOst
                nordText = useSwedishDecimalComma ? rawNord.replacingOccurrences(of: ".", with: ",") : rawNord
            case .sweref99TM:
                let sw = SwedishGrid.toSWEREF99TM(latitude: lat, longitude: lon)
                ostText = String(sw.roundedEasting)
                nordText = String(sw.roundedNorthing)
            case .rt90:
                let rt = SwedishGrid.toRT90(latitude: lat, longitude: lon)
                ostText = String(rt.roundedEasting)
                nordText = String(rt.roundedNorthing)
            }
        } else {
            ostText = ""
            nordText = ""
        }

        let accuracyText = draft.coordinateAccuracyMeters.map { String(max(1, Int($0.rounded()))) } ?? ""

        row[0] = draft.species.trimmingCharacters(in: .whitespacesAndNewlines)
        row[1] = "1"
        row[3] = cleanLocality
        row[4] = ostText
        row[5] = nordText
        row[6] = accuracyText
        row[7] = draft.observationDate
        row[8] = String(draft.publicComment.prefix(1000))
        row[10] = String(draft.privateComment.prefix(1000))
        row[17] = draft.coObserver.trimmingCharacters(in: .whitespacesAndNewlines)

        row[27] = draft.treeStatus
        row[28] = draft.vitalityPercent.map(String.init) ?? ""
        row[29] = draft.stemCircumferenceCm.map(String.init) ?? ""
        row[30] = draft.hollowStage
        row[31] = draft.holeSpecification
        row[32] = draft.mulmVolume
        row[33] = draft.managementNeed
        row[34] = draft.characteristic1
        row[35] = draft.characteristic2
        row[36] = draft.characteristic3
        row[37] = draft.pollardBranchDiameterCm.map(String.init) ?? ""
        row[38] = draft.woodyShrubsUnderCrown
        row[39] = draft.woodyYoungTreesUnderCrown
        row[40] = draft.woodyBroadleafPineUnderCrown
        row[41] = draft.woodySpruceUnderCrown
        row[42] = draft.woodyShrubsOutsideCrown
        row[43] = draft.woodyYoungTreesOutsideCrown
        row[44] = draft.woodyBroadleafPineOutsideCrown
        row[45] = draft.woodySpruceOutsideCrown
        row[46] = draft.surrounding1
        row[47] = draft.surrounding2
        row[48] = draft.surrounding3
        row[49] = draft.landUse

        return row
    }
}

// MARK: - Pure-Swift OOXML (.xlsx) Writer

private enum SimpleXLSXWriter {
    struct Sheet {
        let name: String
        let rows: [[String]]
        let headerRowIndices: Set<Int>
    }

    static func buildWorkbook(sheets: [Sheet]) -> Data {
        var entries: [(path: String, data: Data)] = []

        let overrides = sheets.enumerated().map { idx, _ in
            "<Override PartName=\"/xl/worksheets/sheet\(idx + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
        }.joined()
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
        <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
        \(overrides)
        </Types>
        """
        entries.append(("[Content_Types].xml", Data(contentTypes.utf8)))

        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
        </Relationships>
        """
        entries.append(("_rels/.rels", Data(rootRels.utf8)))

        let sheetNodes = sheets.enumerated().map { idx, s in
            "<sheet name=\"\(xmlEscape(s.name))\" sheetId=\"\(idx + 1)\" r:id=\"rId\(idx + 1)\"/>"
        }.joined()
        let wbXml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
        <sheets>\(sheetNodes)</sheets>
        </workbook>
        """
        entries.append(("xl/workbook.xml", Data(wbXml.utf8)))

        let sheetRels = sheets.enumerated().map { idx, _ in
            "<Relationship Id=\"rId\(idx + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\(idx + 1).xml\"/>"
        }.joined()
        let wbRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        \(sheetRels)
        <Relationship Id="rId\(sheets.count + 1)" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        </Relationships>
        """
        entries.append(("xl/_rels/workbook.xml.rels", Data(wbRels.utf8)))

        let styles = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <fonts count="2">
          <font><sz val="11"/><name val="Calibri"/></font>
          <font><b/><sz val="11"/><name val="Calibri"/></font>
        </fonts>
        <fills count="3">
          <fill><patternFill patternType="none"/></fill>
          <fill><patternFill patternType="gray125"/></fill>
          <fill><patternFill patternType="solid"><fgColor rgb="FFD9EAD3"/></patternFill></fill>
        </fills>
        <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>
        <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
        <cellXfs count="2">
          <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
          <xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1"/>
        </cellXfs>
        </styleSheet>
        """
        entries.append(("xl/styles.xml", Data(styles.utf8)))

        for (idx, sheet) in sheets.enumerated() {
            let xml = buildWorksheetXML(sheet: sheet)
            entries.append(("xl/worksheets/sheet\(idx + 1).xml", Data(xml.utf8)))
        }
        return SimpleZipArchive.create(entries: entries)
    }

    private static func buildWorksheetXML(sheet: Sheet) -> String {
        var out = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <sheetData>
        """
        for (rIdx, row) in sheet.rows.enumerated() {
            let rowNumber = rIdx + 1
            let isHeader = sheet.headerRowIndices.contains(rIdx)
            out += "<row r=\"\(rowNumber)\">"
            for (cIdx, val) in row.enumerated() {
                guard !val.isEmpty else { continue }
                let ref = columnLetters(for: cIdx) + "\(rowNumber)"
                let style = isHeader ? " s=\"1\"" : ""
                if !isHeader, isPlainNumber(val) {
                    out += "<c r=\"\(ref)\"\(style)><v>\(val)</v></c>"
                } else {
                    out += "<c r=\"\(ref)\" t=\"inlineStr\"\(style)><is><t xml:space=\"preserve\">\(xmlEscape(val))</t></is></c>"
                }
            }
            out += "</row>"
        }
        out += "</sheetData></worksheet>"
        return out
    }

    private static func isPlainNumber(_ s: String) -> Bool {
        guard !s.isEmpty, s.first != "0" || s == "0" || s.hasPrefix("0.") else { return false }
        var seenDot = false
        for ch in s {
            if ch == "." {
                if seenDot { return false }
                seenDot = true
            } else if !ch.isASCII || !ch.isNumber {
                return false
            }
        }
        return true
    }

    private static func columnLetters(for zeroBasedIndex: Int) -> String {
        var n = zeroBasedIndex + 1
        var letters = ""
        while n > 0 {
            let rem = (n - 1) % 26
            letters = String(UnicodeScalar(65 + rem)!) + letters
            n = (n - 1) / 26
        }
        return letters
    }

    private static func xmlEscape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

private enum SimpleZipArchive {
    private static let crcTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
            return c
        }
    }()

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for b in data { crc = crcTable[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFFFFFF
    }

    static func create(entries: [(path: String, data: Data)]) -> Data {
        var output = Data()
        var central = Data()
        for entry in entries {
            let nameData = Data(entry.path.utf8)
            let crc = crc32(entry.data)
            let size = UInt32(entry.data.count)
            let offset = UInt32(output.count)

            output.appendLE(UInt32(0x04034B50))
            output.appendLE(UInt16(20))
            output.appendLE(UInt16(0x0800))
            output.appendLE(UInt16(0))
            output.appendLE(UInt16(0))
            output.appendLE(UInt16(0))
            output.appendLE(crc)
            output.appendLE(size)
            output.appendLE(size)
            output.appendLE(UInt16(nameData.count))
            output.appendLE(UInt16(0))
            output.append(nameData)
            output.append(entry.data)

            central.appendLE(UInt32(0x02014B50))
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(0x0800))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(crc)
            central.appendLE(size)
            central.appendLE(size)
            central.appendLE(UInt16(nameData.count))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt32(0))
            central.appendLE(offset)
            central.append(nameData)
        }
        let cdOffset = UInt32(output.count)
        let cdSize = UInt32(central.count)
        output.append(central)

        output.appendLE(UInt32(0x06054B50))
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(entries.count))
        output.appendLE(UInt16(entries.count))
        output.appendLE(cdSize)
        output.appendLE(cdOffset)
        output.appendLE(UInt16(0))
        return output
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
}
