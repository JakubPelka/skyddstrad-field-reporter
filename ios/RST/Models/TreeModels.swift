import CoreLocation
import Foundation

// MARK: - Coordinate Systems & Exact Swedish Grid Projections

public enum TreeCoordinateSystem: String, Codable, CaseIterable, Sendable, Identifiable {
    case wgs84 = "WGS84"
    case sweref99TM = "SWEREF 99 TM"
    case rt90 = "RT90"

    public var id: String { rawValue }
}

public struct GridCoordinate: Equatable, Sendable {
    public let easting: Double
    public let northing: Double
    public var roundedEasting: Int { Int(easting.rounded()) }
    public var roundedNorthing: Int { Int(northing.rounded()) }
}

public enum SwedishGrid {
    private static let a: Double = 6_378_137.0
    private static let f: Double = 1.0 / 298.257222101

    private static func project(
        latitude: Double,
        longitude: Double,
        centralMeridianDeg: Double,
        scale: Double,
        falseNorthing: Double,
        falseEasting: Double
    ) -> GridCoordinate {
        let e2 = f * (2.0 - f)
        let n = f / (2.0 - f)
        let aHat = (a / (1.0 + n)) * (1.0 + 0.25 * n * n + (1.0 / 64.0) * pow(n, 4))

        let A = e2
        let B = (5.0 * e2 * e2 - pow(e2, 3)) / 6.0
        let C = (104.0 * pow(e2, 3) - 45.0 * pow(e2, 4)) / 120.0
        let D = (1237.0 * pow(e2, 4)) / 1260.0

        let beta1 = 0.5 * n - (2.0 / 3.0) * n * n + (5.0 / 16.0) * pow(n, 3) + (41.0 / 180.0) * pow(n, 4)
        let beta2 = (13.0 / 48.0) * n * n - (3.0 / 5.0) * pow(n, 3) + (557.0 / 1440.0) * pow(n, 4)
        let beta3 = (61.0 / 240.0) * pow(n, 3) - (103.0 / 140.0) * pow(n, 4)
        let beta4 = (49561.0 / 161280.0) * pow(n, 4)

        let phi = latitude * .pi / 180.0
        let lambda = longitude * .pi / 180.0
        let lambdaZero = centralMeridianDeg * .pi / 180.0

        let sinPhi = sin(phi)
        let cosPhi = cos(phi)
        let phiStar = phi - sinPhi * cosPhi * (A + B * pow(sinPhi, 2) + C * pow(sinPhi, 4) + D * pow(sinPhi, 6))

        let deltaLambda = lambda - lambdaZero
        let xiPrim = atan(tan(phiStar) / cos(deltaLambda))
        let etaPrim = atanh(cos(phiStar) * sin(deltaLambda))

        let northing = scale * aHat * (
            xiPrim
            + beta1 * sin(2.0 * xiPrim) * cosh(2.0 * etaPrim)
            + beta2 * sin(4.0 * xiPrim) * cosh(4.0 * etaPrim)
            + beta3 * sin(6.0 * xiPrim) * cosh(6.0 * etaPrim)
            + beta4 * sin(8.0 * xiPrim) * cosh(8.0 * etaPrim)
        ) + falseNorthing

        let easting = scale * aHat * (
            etaPrim
            + beta1 * cos(2.0 * xiPrim) * sinh(2.0 * etaPrim)
            + beta2 * cos(4.0 * xiPrim) * sinh(4.0 * etaPrim)
            + beta3 * cos(6.0 * xiPrim) * sinh(6.0 * etaPrim)
            + beta4 * cos(8.0 * xiPrim) * sinh(8.0 * etaPrim)
        ) + falseEasting

        return GridCoordinate(easting: easting, northing: northing)
    }

    public static func toSWEREF99TM(latitude: Double, longitude: Double) -> GridCoordinate {
        project(
            latitude: latitude,
            longitude: longitude,
            centralMeridianDeg: 15.0,
            scale: 0.9996,
            falseNorthing: 0.0,
            falseEasting: 500_000.0
        )
    }

    public static func toRT90(latitude: Double, longitude: Double) -> GridCoordinate {
        project(
            latitude: latitude,
            longitude: longitude,
            centralMeridianDeg: 15.0 + 48.0 / 60.0 + 22.624306 / 3600.0,
            scale: 1.00000561024,
            falseNorthing: -667.711,
            falseEasting: 1_500_064.274
        )
    }

    public static func distanceMeters(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let r = 6_371_000.0
        let p1 = lat1 * .pi / 180.0
        let p2 = lat2 * .pi / 180.0
        let dp = (lat2 - lat1) * .pi / 180.0
        let dl = (lon2 - lon1) * .pi / 180.0
        let h = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2.0 * r * asin(min(1.0, sqrt(h)))
    }
}

// MARK: - Taxon & Form Vocabularies

public struct TreeTaxon: Identifiable, Hashable, Sendable {
    public var id: String { "\(artnamn)|\(scientificName)" }
    public let artnamn: String
    public let scientificName: String
    public let author: String
    public let redlistCategory: String
    public let observationCount25y: Int
}

public struct FormOption: Codable, Hashable, Sendable {
    public let value: String
    public let label: String
}

public struct TreeFormValues: Codable, Sendable {
    public let treeStatus: [FormOption]
    public let hollowStage: [FormOption]
    public let holeSpecification: [FormOption]
    public let mulmVolume: [FormOption]
    public let managementNeed: [FormOption]
    public let characteristics: [FormOption]
    public let vegetationCoverage: [FormOption]
    public let surrounding: [FormOption]
    public let landUse: [FormOption]

    public static let fallback = TreeFormValues(
        treeStatus: ["Levande", "Dött stående", "Dött liggande", "Träd saknas"].map { .init(value: $0, label: $0) },
        hollowStage: [
            "Inga hål synliga",
            "Ingångshål <10 cm i diameter",
            "Ingångshål 10-19 cm i diameter",
            "Ingångshål 20-29 cm i diameter",
            "Ingångshål >= 30 cm i diameter"
        ].map { .init(value: $0, label: $0) },
        holeSpecification: ["I stam ovan mark", "I stam med markkontakt"].map { .init(value: $0, label: $0) },
        mulmVolume: [
            "Mulmvolym ej bedömningsbar",
            "<10 liter mulm",
            "10 liter - 1 m3 mulm",
            "> 1 m3 mulm"
        ].map { .init(value: $0, label: $0) },
        managementNeed: [
            "Akut (inom 2 år)",
            "Snart (inom 3 -10 år)",
            "Framtida (>10 år)",
            "Inget"
        ].map { .init(value: $0, label: $0) },
        characteristics: [
            "Ej bedömt",
            "Stackmyror (endast Formica rufa-gruppen)",
            "Brandspår",
            "Spärrgrenigt träd",
            "Barklös stamved",
            "Savflöde",
            "Övrigt",
            "Askskottsjuka",
            "Almsjuka",
            "Toppbrott/toppkapat (när huvudstammen är av)",
            "Stora delar av kronan beskuren eller avbruten (när flera huvudgrenar är av)"
        ].map { .init(value: $0, label: $0) },
        vegetationCoverage: [
            "Ingen vegetation", "< 25%", "25 - 75%", "> 75%", "Täckning okänd"
        ].map { .init(value: $0, label: $0) },
        surrounding: [
            "Allé", "Vägkant", "Kyrkogård", "Park", "Tomt", "Lövskog", "Barrskog",
            "Blandskog", "Hygge", "Gräsmark", "Åker/vall", "Vatten", "Bebyggelse", "Övrigt"
        ].map { .init(value: $0, label: $0) },
        landUse: [
            "Avverkning", "Bete", "Röjning / gallring", "Markarbete", "Slåtter", "Inget", "Övrigt"
        ].map { .init(value: $0, label: $0) }
    )
}

// MARK: - Existing Tree Record (SLU ArcGIS Layers 0 & 1)

public struct ExistingTreeRecord: Identifiable, Hashable, Sendable {
    public let id: String
    public let latitude: Double
    public let longitude: Double
    public let layerId: Int // 0 = Artportalen, 1 = f.d. Trädportalen, -1 = sample
    public let sourceProject: String
    public let species: String
    public let localName: String
    public let observationDate: String
    public let circumferenceCm: String
    public let treeStatus: String
    public let hollowStage: String
    public let managementNeed: String
    public let accuracyMeters: Double?
    public let artportalenID: String

    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

// MARK: - Locality Candidate

public enum LocalitySource: String, Codable, Sendable {
    case existingTree = "Trädpost"
    case sosWFS = "Artportalen SOS"
    case cached = "Sparad"
    case municipality = "Kommun (fallback)"
}

public struct LocalityCandidate: Identifiable, Hashable, Codable, Sendable {
    public var id: String { "\(name.lowercased())|\(source.rawValue)" }
    public let name: String
    public let source: LocalitySource
    public let distanceMeters: Double?
    public let accuracyMeters: Double?
    public let observationCount: Int?
}

public struct CachedLocality: Codable, Equatable, Sendable {
    public let name: String
    public let latitude: Double
    public let longitude: Double
    public let savedAt: Date
}

// MARK: - SST Validation (Särskilt skyddsvärda träd)

public struct SSTEvaluation: Equatable, Sendable {
    public let passes: Bool
    public let criterion: String?
    public let message: String
}

public enum SSTValidation {
    public static let giantTreeMinDiameterCm: Double = 100.0
    public static let hollowTreeMinDiameterCm: Double = 40.0
    public static let giantTreeMinCircumferenceCm: Double = .pi * giantTreeMinDiameterCm     // ~314.16 cm
    public static let hollowTreeMinCircumferenceCm: Double = .pi * hollowTreeMinDiameterCm   // ~125.66 cm

    public static func hasDevelopedCavity(_ hollowStage: String) -> Bool {
        let lower = hollowStage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        return !lower.contains("inga hål synliga")
    }

    public static func evaluate(stemCircumferenceCm: Double?, hollowStage: String) -> SSTEvaluation {
        guard let circumference = stemCircumferenceCm, circumference.isFinite, circumference > 0 else {
            return SSTEvaluation(passes: false, criterion: nil, message: "Stamomkrets saknas.")
        }
        if circumference > giantTreeMinCircumferenceCm {
            return SSTEvaluation(
                passes: true,
                criterion: "Jätteträd",
                message: "SST-kontroll OK: Jätteträd (omkrets \(Int(circumference.rounded())) cm → diameter > 100 cm)."
            )
        }
        if circumference > hollowTreeMinCircumferenceCm && hasDevelopedCavity(hollowStage) {
            return SSTEvaluation(
                passes: true,
                criterion: "Grovt hålträd",
                message: "SST-kontroll OK: Grovt hålträd (omkrets \(Int(circumference.rounded())) cm → diameter > 40 cm + synlig hålighet)."
            )
        }
        return SSTEvaluation(
            passes: false,
            criterion: nil,
            message: "Uppfyller ej fältkriteriet: kräver stamomkrets > 314 cm (jätteträd) eller > 126 cm med utvecklad hålighet (grovt hålträd). Ålderskriteriet kontrolleras ej i appen."
        )
    }
}

// MARK: - Tree Draft (Matches Artportalen Projekt: Skyddsvärda träd 50-col Template)

public struct TreeDraft: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date

    // Core fields (Grunduppgifter)
    public var species: String
    public var scientificName: String
    public var observationDate: String // yyyy-MM-dd
    public var localName: String
    public var latitude: Double?
    public var longitude: Double?
    public var coordinateAccuracyMeters: Double?
    public var stemCircumferenceCm: Int?
    public var treeStatus: String
    public var vitalityPercent: Int?
    public var hollowStage: String
    public var managementNeed: String

    // Optional project parameters (Ytterligare attribut)
    public var holeSpecification: String
    public var mulmVolume: String
    public var characteristic1: String
    public var characteristic2: String
    public var characteristic3: String
    public var pollardBranchDiameterCm: Int?
    public var woodyShrubsUnderCrown: String
    public var woodyYoungTreesUnderCrown: String
    public var woodyBroadleafPineUnderCrown: String
    public var woodySpruceUnderCrown: String
    public var woodyShrubsOutsideCrown: String
    public var woodyYoungTreesOutsideCrown: String
    public var woodyBroadleafPineOutsideCrown: String
    public var woodySpruceOutsideCrown: String
    public var surrounding1: String
    public var surrounding2: String
    public var surrounding3: String
    public var landUse: String
    public var publicComment: String
    public var privateComment: String
    public var coObserver: String
    public var snappedToExistingTreeID: String?
    public var rawVoiceTranscript: String?
    /// Local JPEG filenames stored in `TreePhotoStore` and linked directly to this tree point.
    public var photoFilenames: [String]

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        species: String = "",
        scientificName: String = "",
        observationDate: String = TreeDraft.todayDateString(),
        localName: String = "",
        latitude: Double? = nil,
        longitude: Double? = nil,
        coordinateAccuracyMeters: Double? = nil,
        stemCircumferenceCm: Int? = nil,
        treeStatus: String = "Levande",
        vitalityPercent: Int? = nil,
        hollowStage: String = "Inga hål synliga",
        managementNeed: String = "Inget",
        holeSpecification: String = "",
        mulmVolume: String = "",
        characteristic1: String = "",
        characteristic2: String = "",
        characteristic3: String = "",
        pollardBranchDiameterCm: Int? = nil,
        woodyShrubsUnderCrown: String = "",
        woodyYoungTreesUnderCrown: String = "",
        woodyBroadleafPineUnderCrown: String = "",
        woodySpruceUnderCrown: String = "",
        woodyShrubsOutsideCrown: String = "",
        woodyYoungTreesOutsideCrown: String = "",
        woodyBroadleafPineOutsideCrown: String = "",
        woodySpruceOutsideCrown: String = "",
        surrounding1: String = "",
        surrounding2: String = "",
        surrounding3: String = "",
        landUse: String = "",
        publicComment: String = "",
        privateComment: String = "",
        coObserver: String = "",
        snappedToExistingTreeID: String? = nil,
        rawVoiceTranscript: String? = nil,
        photoFilenames: [String] = []
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.species = species
        self.scientificName = scientificName
        self.observationDate = observationDate
        self.localName = localName
        self.latitude = latitude
        self.longitude = longitude
        self.coordinateAccuracyMeters = coordinateAccuracyMeters
        self.stemCircumferenceCm = stemCircumferenceCm
        self.treeStatus = treeStatus
        self.vitalityPercent = vitalityPercent
        self.hollowStage = hollowStage
        self.managementNeed = managementNeed
        self.holeSpecification = holeSpecification
        self.mulmVolume = mulmVolume
        self.characteristic1 = characteristic1
        self.characteristic2 = characteristic2
        self.characteristic3 = characteristic3
        self.pollardBranchDiameterCm = pollardBranchDiameterCm
        self.woodyShrubsUnderCrown = woodyShrubsUnderCrown
        self.woodyYoungTreesUnderCrown = woodyYoungTreesUnderCrown
        self.woodyBroadleafPineUnderCrown = woodyBroadleafPineUnderCrown
        self.woodySpruceUnderCrown = woodySpruceUnderCrown
        self.woodyShrubsOutsideCrown = woodyShrubsOutsideCrown
        self.woodyYoungTreesOutsideCrown = woodyYoungTreesOutsideCrown
        self.woodyBroadleafPineOutsideCrown = woodyBroadleafPineOutsideCrown
        self.woodySpruceOutsideCrown = woodySpruceOutsideCrown
        self.surrounding1 = surrounding1
        self.surrounding2 = surrounding2
        self.surrounding3 = surrounding3
        self.landUse = landUse
        self.publicComment = publicComment
        self.privateComment = privateComment
        self.coObserver = coObserver
        self.snappedToExistingTreeID = snappedToExistingTreeID
        self.rawVoiceTranscript = rawVoiceTranscript
        self.photoFilenames = photoFilenames
    }

    /// Backward-compatible decoder so existing saved drafts without `photoFilenames` load cleanly.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        species = try c.decode(String.self, forKey: .species)
        scientificName = try c.decode(String.self, forKey: .scientificName)
        observationDate = try c.decode(String.self, forKey: .observationDate)
        localName = try c.decode(String.self, forKey: .localName)
        latitude = try c.decodeIfPresent(Double.self, forKey: .latitude)
        longitude = try c.decodeIfPresent(Double.self, forKey: .longitude)
        coordinateAccuracyMeters = try c.decodeIfPresent(Double.self, forKey: .coordinateAccuracyMeters)
        stemCircumferenceCm = try c.decodeIfPresent(Int.self, forKey: .stemCircumferenceCm)
        treeStatus = try c.decode(String.self, forKey: .treeStatus)
        vitalityPercent = try c.decodeIfPresent(Int.self, forKey: .vitalityPercent)
        hollowStage = try c.decode(String.self, forKey: .hollowStage)
        managementNeed = try c.decode(String.self, forKey: .managementNeed)
        holeSpecification = try c.decode(String.self, forKey: .holeSpecification)
        mulmVolume = try c.decode(String.self, forKey: .mulmVolume)
        characteristic1 = try c.decode(String.self, forKey: .characteristic1)
        characteristic2 = try c.decode(String.self, forKey: .characteristic2)
        characteristic3 = try c.decode(String.self, forKey: .characteristic3)
        pollardBranchDiameterCm = try c.decodeIfPresent(Int.self, forKey: .pollardBranchDiameterCm)
        woodyShrubsUnderCrown = try c.decode(String.self, forKey: .woodyShrubsUnderCrown)
        woodyYoungTreesUnderCrown = try c.decode(String.self, forKey: .woodyYoungTreesUnderCrown)
        woodyBroadleafPineUnderCrown = try c.decode(String.self, forKey: .woodyBroadleafPineUnderCrown)
        woodySpruceUnderCrown = try c.decode(String.self, forKey: .woodySpruceUnderCrown)
        woodyShrubsOutsideCrown = try c.decode(String.self, forKey: .woodyShrubsOutsideCrown)
        woodyYoungTreesOutsideCrown = try c.decode(String.self, forKey: .woodyYoungTreesOutsideCrown)
        woodyBroadleafPineOutsideCrown = try c.decode(String.self, forKey: .woodyBroadleafPineOutsideCrown)
        woodySpruceOutsideCrown = try c.decode(String.self, forKey: .woodySpruceOutsideCrown)
        surrounding1 = try c.decode(String.self, forKey: .surrounding1)
        surrounding2 = try c.decode(String.self, forKey: .surrounding2)
        surrounding3 = try c.decode(String.self, forKey: .surrounding3)
        landUse = try c.decode(String.self, forKey: .landUse)
        publicComment = try c.decode(String.self, forKey: .publicComment)
        privateComment = try c.decode(String.self, forKey: .privateComment)
        coObserver = try c.decode(String.self, forKey: .coObserver)
        snappedToExistingTreeID = try c.decodeIfPresent(String.self, forKey: .snappedToExistingTreeID)
        rawVoiceTranscript = try c.decodeIfPresent(String.self, forKey: .rawVoiceTranscript)
        photoFilenames = try c.decodeIfPresent([String].self, forKey: .photoFilenames) ?? []
    }

    public static func todayDateString() -> String {
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(identifier: "Europe/Stockholm") ?? .current
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: Date())
    }

    public var sstEvaluation: SSTEvaluation {
        if treeStatus == "Träd saknas" {
            return SSTEvaluation(
                passes: true,
                criterion: "Träd saknas",
                message: "Träd saknas – stamomkrets, vitalitet, hålstadium och åtgärdsbehov krävs ej."
            )
        }
        return SSTValidation.evaluate(
            stemCircumferenceCm: stemCircumferenceCm.map(Double.init),
            hollowStage: hollowStage
        )
    }

    /// Core required fields per `skyddstrad-field-reporter` specification (and Issue #7:
    /// when `treeStatus == "Träd saknas"`, circumference/vitality/hollow/management are optional).
    public var missingCoreFields: [String] {
        var missing: [String] = []
        if species.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { missing.append("Artnamn") }
        if observationDate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { missing.append("Observationsdatum") }
        if localName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { missing.append("Lokalnamn") }
        if latitude == nil || longitude == nil { missing.append("Position (GPS/karta)") }
        if coordinateAccuracyMeters == nil { missing.append("Noggrannhet") }
        if treeStatus.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { missing.append("Trädstatus") }

        guard treeStatus != "Träd saknas" else {
            return missing
        }

        if stemCircumferenceCm == nil { missing.append("Stamomkrets (cm)") }
        if treeStatus == "Levande" && vitalityPercent == nil { missing.append("Vitalitet (%)") }
        if hollowStage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { missing.append("Hålstadium") }
        if managementNeed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { missing.append("Åtgärdsbehov") }
        return missing
    }
}
