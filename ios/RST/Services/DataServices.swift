import CoreLocation
import Foundation
import MapKit

// MARK: - Bundled Data Loader (TaxonList.csv + form-values.json + municipalities.scb.geojson)

public enum TreeCatalogLoader {
    public static func loadTaxa() -> [TreeTaxon] {
        guard let url = Bundle.main.url(forResource: "TaxonList", withExtension: "csv"),
              let raw = try? String(contentsOf: url, encoding: .utf8) else {
            return []
        }
        var result: [TreeTaxon] = []
        let lines = raw.components(separatedBy: .newlines)
        for (idx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if idx == 0 && trimmed.lowercased().hasPrefix("artnamn;") { continue }
            let cols = trimmed.components(separatedBy: ";")
            guard !cols.isEmpty else { continue }
            let artnamn = cols[0].trimmingCharacters(in: .whitespaces)
            guard !artnamn.isEmpty else { continue }
            let sci = cols.count > 1 ? cols[1].trimmingCharacters(in: .whitespaces) : ""
            let author = cols.count > 2 ? cols[2].trimmingCharacters(in: .whitespaces) : ""
            let redlist = cols.count > 3 ? cols[3].trimmingCharacters(in: .whitespaces) : ""
            let count = cols.count > 4 ? (Int(cols[4].trimmingCharacters(in: .whitespaces)) ?? 0) : 0
            result.append(TreeTaxon(
                artnamn: artnamn,
                scientificName: sci,
                author: author,
                redlistCategory: redlist,
                observationCount25y: count
            ))
        }
        return result.sorted { $0.observationCount25y > $1.observationCount25y }
    }

    public static func loadFormValues() -> TreeFormValues {
        guard let url = Bundle.main.url(forResource: "form-values", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(TreeFormValues.self, from: data) else {
            return .fallback
        }
        return decoded
    }
}

// MARK: - SLU Public ArcGIS Skyddsvärda Träd Layer Service (Layers 0 & 1)

public actor SLUTreeLayerService {
    public static let shared = SLUTreeLayerService()

    private let arcgisItemId = "3e9aa2c4fe1243d0afb181b8db1de1a4"
    private let layerIds = [0, 1] // 0 = Artportalen, 1 = f.d. Trädportalen
    private var resolvedServiceURL: String?

    public func loadTrees(in region: MKCoordinateRegion) async throws -> [ExistingTreeRecord] {
        let west = region.center.longitude - region.span.longitudeDelta * 0.6
        let east = region.center.longitude + region.span.longitudeDelta * 0.6
        let south = region.center.latitude - region.span.latitudeDelta * 0.6
        let north = region.center.latitude + region.span.latitudeDelta * 0.6

        do {
            let serviceURL = try await resolveServiceURL()
            var combined: [ExistingTreeRecord] = []
            try await withThrowingTaskGroup(of: [ExistingTreeRecord].self) { group in
                for layerId in layerIds {
                    group.addTask {
                        try await self.queryLayer(
                            serviceURL: serviceURL,
                            layerId: layerId,
                            west: west, south: south, east: east, north: north
                        )
                    }
                }
                for try await batch in group {
                    combined.append(contentsOf: batch)
                }
            }
            return combined
        } catch {
            let fallback = loadSampleTrees()
            if !fallback.isEmpty { return fallback }
            throw error
        }
    }

    private func resolveServiceURL() async throws -> String {
        if let cached = resolvedServiceURL { return cached }
        guard let url = URL(string: "https://www.arcgis.com/sharing/rest/content/items/\(arcgisItemId)?f=json") else {
            throw URLError(.badURL)
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard var rawURL = json?["url"] as? String, !rawURL.isEmpty else {
            throw URLError(.cannotParseResponse)
        }
        while rawURL.hasSuffix("/") { rawURL.removeLast() }
        if let range = rawURL.range(of: #"/(FeatureServer|MapServer)/\d+$"#, options: [.regularExpression, .caseInsensitive]) {
            let matched = String(rawURL[range])
            if let lastSlash = matched.lastIndex(of: "/") {
                let prefixLen = matched.distance(from: matched.startIndex, to: lastSlash)
                rawURL = String(rawURL[..<rawURL.index(range.lowerBound, offsetBy: prefixLen)])
            }
        }
        resolvedServiceURL = rawURL
        return rawURL
    }

    private func queryLayer(
        serviceURL: String,
        layerId: Int,
        west: Double, south: Double, east: Double, north: Double
    ) async throws -> [ExistingTreeRecord] {
        guard var components = URLComponents(string: "\(serviceURL)/\(layerId)/query") else {
            throw URLError(.badURL)
        }
        let envelope: [String: Any] = [
            "xmin": west, "ymin": south, "xmax": east, "ymax": north,
            "spatialReference": ["wkid": 4326]
        ]
        let envData = try JSONSerialization.data(withJSONObject: envelope)
        let envStr = String(decoding: envData, as: UTF8.self)

        components.queryItems = [
            .init(name: "f", value: "json"),
            .init(name: "where", value: "1=1"),
            .init(name: "outFields", value: "*"),
            .init(name: "returnGeometry", value: "true"),
            .init(name: "geometry", value: envStr),
            .init(name: "geometryType", value: "esriGeometryEnvelope"),
            .init(name: "inSR", value: "4326"),
            .init(name: "outSR", value: "4326"),
            .init(name: "spatialRel", value: "esriSpatialRelIntersects"),
            .init(name: "resultRecordCount", value: "1000")
        ]
        guard let url = components.url else { throw URLError(.badURL) }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let features = root["features"] as? [[String: Any]] else {
            return []
        }

        let projectLabel = layerId == 1 ? "f.d. Trädportalen" : "Artportalen"
        var out: [ExistingTreeRecord] = []
        for feat in features {
            guard let geom = feat["geometry"] as? [String: Any],
                  let attrs = feat["attributes"] as? [String: Any],
                  let lon = geom["x"] as? Double,
                  let lat = geom["y"] as? Double,
                  lat.isFinite, lon.isFinite else { continue }

            let apID = Self.firstString(attrs, keys: ["id_artportalen", "OBJECTID", "objectid"])
            let id = "\(layerId):\(apID.isEmpty ? "\(lat),\(lon)" : apID)"
            let species = Self.firstString(attrs, keys: ["artnamn", "Artnamn", "species", "vernacularName"], fallback: "Befintligt träd")
            let rawLocal = Self.firstString(attrs, keys: ["lokalnamn", "Lokalnamn", "locality"])
            let cleanLocal = RSTLocalityService.stripProvinceSuffix(rawLocal)
            let circum = Self.firstString(attrs, keys: ["stamomkrets", "Stamomkrets", "stemCircumferenceCm", "omkrets"])
            let status = Self.firstString(attrs, keys: ["tradstatus", "Trädstatus", "treeStatus"])
            let hollow = Self.firstString(attrs, keys: ["halstadium", "Hålstadium"])
            let mgmt = Self.firstString(attrs, keys: ["atgardsbehov", "Åtgärdsbehov"])
            let dateStr = Self.extractDate(attrs)
            let accVal = (attrs["noggrannhet"] as? Double)
                ?? (attrs["noggrannhet"] as? Int).map(Double.init)
                ?? (attrs["Noggrannhet"] as? Double)

            out.append(ExistingTreeRecord(
                id: id,
                latitude: lat,
                longitude: lon,
                layerId: layerId,
                sourceProject: projectLabel,
                species: species,
                localName: cleanLocal,
                observationDate: dateStr,
                circumferenceCm: circum,
                treeStatus: status,
                hollowStage: hollow,
                managementNeed: mgmt,
                accuracyMeters: accVal,
                artportalenID: apID
            ))
        }
        return out
    }

    private func loadSampleTrees() -> [ExistingTreeRecord] {
        guard let url = Bundle.main.url(forResource: "existing-trees.sample", withExtension: "geojson"),
              let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let features = root["features"] as? [[String: Any]] else {
            return []
        }
        return features.compactMap { feat in
            guard let geom = feat["geometry"] as? [String: Any],
                  (geom["type"] as? String) == "Point",
                  let coords = geom["coordinates"] as? [Double], coords.count >= 2 else { return nil }
            let attrs = (feat["properties"] as? [String: Any]) ?? [:]
            return ExistingTreeRecord(
                id: "sample:\(coords[1]),\(coords[0])",
                latitude: coords[1],
                longitude: coords[0],
                layerId: -1,
                sourceProject: "Exempeldata",
                species: Self.firstString(attrs, keys: ["artnamn", "species"], fallback: "Befintligt träd"),
                localName: RSTLocalityService.stripProvinceSuffix(Self.firstString(attrs, keys: ["lokalnamn"])),
                observationDate: Self.extractDate(attrs),
                circumferenceCm: Self.firstString(attrs, keys: ["stamomkrets"]),
                treeStatus: Self.firstString(attrs, keys: ["tradstatus"]),
                hollowStage: Self.firstString(attrs, keys: ["halstadium"]),
                managementNeed: Self.firstString(attrs, keys: ["atgardsbehov"]),
                accuracyMeters: attrs["noggrannhet"] as? Double,
                artportalenID: Self.firstString(attrs, keys: ["id_artportalen"])
            )
        }
    }

    private static func firstString(_ dict: [String: Any], keys: [String], fallback: String = "") -> String {
        for key in keys {
            if let val = dict[key] {
                if let s = val as? String {
                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { return t }
                } else if let n = val as? NSNumber {
                    return n.stringValue
                }
            }
        }
        return fallback
    }

    private static func extractDate(_ dict: [String: Any]) -> String {
        let keys = ["startdatum", "Startdatum", "observationsdatum", "Observationsdatum", "fynddatum", "datum", "inventeringsdatum", "eventDate"]
        for key in keys {
            guard let val = dict[key] else { continue }
            if let ms = val as? Double, ms > 100_000_000_000 {
                let d = Date(timeIntervalSince1970: ms / 1000.0)
                let fmt = DateFormatter()
                fmt.locale = Locale(identifier: "en_US_POSIX")
                fmt.dateFormat = "yyyy-MM-dd"
                return fmt.string(from: d)
            }
            if let s = val as? String {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.count >= 10 { return String(t.prefix(10)) }
                if !t.isEmpty { return t }
            }
        }
        return ""
    }
}

// MARK: - 3-Tier Locality Candidate Service (Existing Trees -> SLU SOS WFS -> SCB Municipality Fallback)

public actor RSTLocalityService {
    public static let shared = RSTLocalityService()

    private static let swedishProvinceCodes: Set<String> = [
        "sk", "bl", "hl", "sm", "öl", "gtl", "go", "boh", "bo", "dls", "ds",
        "vg", "ög", "srm", "sö", "upl", "up", "vsm", "vs", "nrk", "nä",
        "vrm", "vr", "dlr", "dr", "gst", "gä", "hls", "hs", "mpd", "me",
        "ång", "ån", "hrj", "hr", "jmt", "jä", "vb", "nb",
        "åsl", "ås", "lyl", "ly", "pl", "pi", "lul", "lu", "tl", "to"
    ]

    public nonisolated static func stripProvinceSuffix(_ rawName: String) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let commaIdx = trimmed.lastIndex(of: ",") else { return trimmed }
        let suffix = trimmed[trimmed.index(after: commaIdx)...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard swedishProvinceCodes.contains(suffix) else { return trimmed }
        let base = trimmed[..<commaIdx].trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty ? trimmed : base
    }

    private var cachedMunicipalities: [MunicipalityPolygon]?

    public func suggestLocalities(
        latitude: Double,
        longitude: Double,
        existingTrees: [ExistingTreeRecord],
        cachedLocalities: [CachedLocality],
        querySOS: Bool = true
    ) async -> [LocalityCandidate] {
        var byKey: [String: LocalityCandidate] = [:]

        func upsert(_ cand: LocalityCandidate) {
            let clean = Self.stripProvinceSuffix(cand.name)
            guard !clean.isEmpty else { return }
            let key = clean.lowercased()
            if let existing = byKey[key] {
                let bestDist = min(existing.distanceMeters ?? .infinity, cand.distanceMeters ?? .infinity)
                let preferredSource: LocalitySource = (existing.source == .existingTree || cand.source == .existingTree)
                    ? .existingTree : existing.source
                byKey[key] = LocalityCandidate(
                    name: clean,
                    source: preferredSource,
                    distanceMeters: bestDist.isFinite ? bestDist : nil,
                    accuracyMeters: existing.accuracyMeters ?? cand.accuracyMeters,
                    observationCount: (existing.observationCount ?? 0) + (cand.observationCount ?? 0)
                )
            } else {
                byKey[key] = LocalityCandidate(
                    name: clean,
                    source: cand.source,
                    distanceMeters: cand.distanceMeters,
                    accuracyMeters: cand.accuracyMeters,
                    observationCount: cand.observationCount
                )
            }
        }

        // 1. Nearby existing SLU tree records (within 1500 m)
        for tree in existingTrees where !tree.localName.isEmpty {
            let dist = SwedishGrid.distanceMeters(lat1: latitude, lon1: longitude, lat2: tree.latitude, lon2: tree.longitude)
            guard dist <= 1500 else { continue }
            upsert(LocalityCandidate(
                name: tree.localName,
                source: .existingTree,
                distanceMeters: dist,
                accuracyMeters: tree.accuracyMeters,
                observationCount: 1
            ))
        }

        // 2. Public read-only SLU SOS WFS (Artportalen dataProviderId=1, radius 1000 m around selected point)
        if querySOS {
            let sosResults = (try? await fetchSOSLocalities(latitude: latitude, longitude: longitude, radiusMeters: 1000)) ?? []
            for item in sosResults {
                upsert(item)
            }
        }

        // 3. Offline cached localities (within 1500 m)
        for c in cachedLocalities {
            let dist = SwedishGrid.distanceMeters(lat1: latitude, lon1: longitude, lat2: c.latitude, lon2: c.longitude)
            guard dist <= 1500 else { continue }
            upsert(LocalityCandidate(
                name: c.name,
                source: .cached,
                distanceMeters: dist,
                accuracyMeters: nil,
                observationCount: nil
            ))
        }

        var ranked = byKey.values.sorted { lhs, rhs in
            let lIn = (lhs.distanceMeters ?? .infinity) <= (lhs.accuracyMeters ?? -1)
            let rIn = (rhs.distanceMeters ?? .infinity) <= (rhs.accuracyMeters ?? -1)
            if lIn != rIn { return lIn }
            let ld = lhs.distanceMeters ?? .infinity
            let rd = rhs.distanceMeters ?? .infinity
            if abs(ld - rd) > 25 { return ld < rd }
            return (lhs.observationCount ?? 0) > (rhs.observationCount ?? 0)
        }

        // 4. SCB Municipality boundary fallback (always appended last so user has a valid fallback)
        if let muniName = findMunicipalityName(latitude: latitude, longitude: longitude) {
            let label = muniName.lowercased().hasSuffix("kommun") ? muniName : "\(muniName)s kommun"
            if !ranked.contains(where: { $0.name.caseInsensitiveCompare(label) == .orderedSame || $0.name.caseInsensitiveCompare(muniName) == .orderedSame }) {
                ranked.append(LocalityCandidate(
                    name: label,
                    source: .municipality,
                    distanceMeters: nil,
                    accuracyMeters: nil,
                    observationCount: nil
                ))
            }
        }

        return Array(ranked.prefix(10))
    }

    private func fetchSOSLocalities(latitude: Double, longitude: Double, radiusMeters: Double) async throws -> [LocalityCandidate] {
        let angle = radiusMeters / 6_335_000.0
        let latRad = latitude * .pi / 180.0
        let latOffset = angle * 180.0 / .pi
        let lonOffset = asin(min(1.0, sin(angle) / max(0.01, cos(latRad)))) * 180.0 / .pi

        let bbox = String(
            format: "BBOX(pointLocation,%.5f,%.5f,%.5f,%.5f,'CRS:84')",
            locale: Locale(identifier: "en_US_POSIX"),
            longitude - lonOffset, latitude - latOffset, longitude + lonOffset, latitude + latOffset
        )
        let filter = "dataProviderId = 1 AND isPresentObservation = true AND locality IS NOT NULL AND \(bbox)"

        var components = URLComponents()
        components.scheme = "https"
        components.host = "sosgeo.artdata.slu.se"
        components.path = "/geoserver/SOS/ows"
        components.queryItems = [
            .init(name: "service", value: "WFS"),
            .init(name: "version", value: "2.0.0"),
            .init(name: "request", value: "GetFeature"),
            .init(name: "typeNames", value: "SOS:SpeciesObservations"),
            .init(name: "outputFormat", value: "application/json"),
            .init(name: "propertyName", value: "locality,decimalLatitude,decimalLongitude,coordinateUncertaintyInMeters,dataProviderId,isPresentObservation"),
            .init(name: "count", value: "150"),
            .init(name: "CQL_FILTER", value: filter)
        ]
        guard let url = components.url else { return [] }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return [] }

        struct WFSCollection: Decodable {
            struct Feature: Decodable {
                struct Props: Decodable {
                    let locality: String?
                    let decimalLatitude: Double?
                    let decimalLongitude: Double?
                    let coordinateUncertaintyInMeters: Double?
                    let dataProviderId: Int?
                    let isPresentObservation: Bool?
                }
                let properties: Props?
            }
            let features: [Feature]
        }

        let decoded = try JSONDecoder().decode(WFSCollection.self, from: data)
        var buckets: [String: (name: String, dist: Double, unc: Double?, count: Int)] = [:]
        for f in decoded.features {
            guard let p = f.properties,
                  p.dataProviderId == 1,
                  p.isPresentObservation != false,
                  let rawLoc = p.locality,
                  let lat = p.decimalLatitude,
                  let lon = p.decimalLongitude else { continue }
            if let unc = p.coordinateUncertaintyInMeters, unc > 1000 { continue }
            let clean = Self.stripProvinceSuffix(rawLoc)
            guard !clean.isEmpty else { continue }
            let dist = SwedishGrid.distanceMeters(lat1: latitude, lon1: longitude, lat2: lat, lon2: lon)
            guard dist <= radiusMeters * 1.3 else { continue }
            let key = clean.lowercased()
            if var ex = buckets[key] {
                ex.dist = min(ex.dist, dist)
                ex.count += 1
                if let u = p.coordinateUncertaintyInMeters {
                    ex.unc = ex.unc.map { min($0, u) } ?? u
                }
                buckets[key] = ex
            } else {
                buckets[key] = (clean, dist, p.coordinateUncertaintyInMeters, 1)
            }
        }
        return buckets.values.map {
            LocalityCandidate(
                name: $0.name,
                source: .sosWFS,
                distanceMeters: $0.dist,
                accuracyMeters: $0.unc,
                observationCount: $0.count
            )
        }
    }

    // MARK: - SCB Municipality Point-in-Polygon Fallback

    private struct MunicipalityPolygon {
        let name: String
        let minLon: Double
        let maxLon: Double
        let minLat: Double
        let maxLat: Double
        let rings: [[(Double, Double)]] // exterior rings
    }

    private func loadMunicipalities() -> [MunicipalityPolygon] {
        if let cached = cachedMunicipalities { return cached }
        guard let url = Bundle.main.url(forResource: "municipalities.scb", withExtension: "geojson"),
              let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let features = root["features"] as? [[String: Any]] else {
            cachedMunicipalities = []
            return []
        }

        let nameKeys = ["kommunnamn", "KOMMUNNAMN", "Kommunnamn", "kommunnamn_scb", "name", "NAMN", "KnNamn"]
        var parsed: [MunicipalityPolygon] = []

        for feat in features {
            guard let props = feat["properties"] as? [String: Any],
                  let geom = feat["geometry"] as? [String: Any],
                  let type = geom["type"] as? String else { continue }

            let name = nameKeys.compactMap { props[$0] as? String }.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty else { continue }

            var rings: [[(Double, Double)]] = []
            if type == "Polygon", let rawRings = geom["coordinates"] as? [[[Double]]], let outer = rawRings.first {
                rings.append(outer.compactMap { $0.count >= 2 ? ($0[0], $0[1]) : nil })
            } else if type == "MultiPolygon", let polys = geom["coordinates"] as? [[[[Double]]]] {
                for poly in polys {
                    if let outer = poly.first {
                        rings.append(outer.compactMap { $0.count >= 2 ? ($0[0], $0[1]) : nil })
                    }
                }
            }
            guard !rings.isEmpty else { continue }

            var minLon = Double.greatestFiniteMagnitude, maxLon = -Double.greatestFiniteMagnitude
            var minLat = Double.greatestFiniteMagnitude, maxLat = -Double.greatestFiniteMagnitude
            for ring in rings {
                for (x, y) in ring {
                    if x < minLon { minLon = x }
                    if x > maxLon { maxLon = x }
                    if y < minLat { minLat = y }
                    if y > maxLat { maxLat = y }
                }
            }
            parsed.append(MunicipalityPolygon(name: name, minLon: minLon, maxLon: maxLon, minLat: minLat, maxLat: maxLat, rings: rings))
        }
        cachedMunicipalities = parsed
        return parsed
    }

    private func findMunicipalityName(latitude: Double, longitude: Double) -> String? {
        for muni in loadMunicipalities() {
            guard longitude >= muni.minLon, longitude <= muni.maxLon,
                  latitude >= muni.minLat, latitude <= muni.maxLat else { continue }
            for ring in muni.rings {
                if Self.pointInRing(x: longitude, y: latitude, ring: ring) {
                    return muni.name
                }
            }
        }
        return nil
    }

    private static func pointInRing(x: Double, y: Double, ring: [(Double, Double)]) -> Bool {
        guard ring.count >= 3 else { return false }
        var inside = false
        var j = ring.count - 1
        for i in 0..<ring.count {
            let xi = ring[i].0, yi = ring[i].1
            let xj = ring[j].0, yj = ring[j].1
            let intersects = ((yi > y) != (yj > y)) && (x < (xj - xi) * (y - yi) / ((yj - yi) == 0 ? 1e-12 : (yj - yi)) + xi)
            if intersects { inside.toggle() }
            j = i
        }
        return inside
    }
}

// MARK: - Durable Atomic Local Store

public struct RSTSnapshot: Codable, Sendable {
    public var drafts: [TreeDraft] = []
    public var cachedLocalities: [CachedLocality] = []
}

public actor TreeStore {
    public static let shared = TreeStore()

    private let fileURL: URL
    private var snapshot: RSTSnapshot
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("RST", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("tree_drafts_v1.json")

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec

        if let data = try? Data(contentsOf: fileURL),
           let loaded = try? dec.decode(RSTSnapshot.self, from: data) {
            self.snapshot = loaded
        } else {
            self.snapshot = RSTSnapshot()
        }
    }

    public func allDrafts() -> [TreeDraft] {
        snapshot.drafts.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func cachedLocalities() -> [CachedLocality] {
        snapshot.cachedLocalities
    }

    public func upsert(_ draft: TreeDraft) throws {
        var copy = draft
        copy.updatedAt = Date()
        if let idx = snapshot.drafts.firstIndex(where: { $0.id == copy.id }) {
            snapshot.drafts[idx] = copy
        } else {
            snapshot.drafts.insert(copy, at: 0)
        }
        if let lat = copy.latitude, let lon = copy.longitude {
            let cleanLoc = RSTLocalityService.stripProvinceSuffix(copy.localName)
            if !cleanLoc.isEmpty {
                snapshot.cachedLocalities.removeAll { $0.name.caseInsensitiveCompare(cleanLoc) == .orderedSame }
                snapshot.cachedLocalities.insert(CachedLocality(name: cleanLoc, latitude: lat, longitude: lon, savedAt: Date()), at: 0)
                snapshot.cachedLocalities = Array(snapshot.cachedLocalities.prefix(50))
            }
        }
        try persist()
    }

    public func delete(id: UUID) throws {
        snapshot.drafts.removeAll { $0.id == id }
        try persist()
    }

    public func clearAll() throws {
        snapshot.drafts = []
        try persist()
    }

    public func exportBackupJSON() throws -> Data {
        try encoder.encode(snapshot)
    }

    private func persist() throws {
        let data = try encoder.encode(snapshot)
        try data.write(to: fileURL, options: .atomic)
    }
}
