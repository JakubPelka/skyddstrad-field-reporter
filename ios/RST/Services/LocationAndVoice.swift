import AVFoundation
import CoreLocation
import Foundation
import Speech

// MARK: - Field GPS Manager (Separates Continuous User GPS from Locked Tree Point)

@MainActor
final class RSTLocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    @Published private(set) var currentLocation: CLLocation?
    @Published private(set) var isTracking: Bool = false
    @Published private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined

    private var oneShotContinuations: [CheckedContinuation<CLLocation?, Never>] = []
    private var oneShotTimeoutTask: Task<Void, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        authorizationStatus = manager.authorizationStatus
        currentLocation = manager.location
    }

    func requestPermission() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    func toggleTracking() {
        if isTracking {
            stopTracking()
        } else {
            startTracking()
        }
    }

    func startTracking() {
        requestPermission()
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 2
        manager.startUpdatingLocation()
        isTracking = true
    }

    func stopTracking() {
        manager.stopUpdatingLocation()
        isTracking = false
    }

    /// Acquires a fresh GPS fix (rejecting stale cached fixes older than 12s) for locking a tree point.
    func snapshotFreshFix(timeoutSeconds: TimeInterval = 4.0) async -> CLLocation? {
        if let loc = currentLocation,
           loc.horizontalAccuracy >= 0,
           loc.horizontalAccuracy <= 15,
           abs(loc.timestamp.timeIntervalSinceNow) <= 8 {
            return loc
        }
        requestPermission()
        let wasTracking = isTracking
        return await withCheckedContinuation { cont in
            oneShotContinuations.append(cont)
            if oneShotContinuations.count == 1 {
                manager.desiredAccuracy = kCLLocationAccuracyBest
                manager.startUpdatingLocation()
                oneShotTimeoutTask?.cancel()
                oneShotTimeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    guard let self else { return }
                    let fallback = self.currentLocation ?? self.manager.location
                    self.finishOneShot(with: fallback, keepTracking: wasTracking)
                }
            }
        }
    }

    private func finishOneShot(with location: CLLocation?, keepTracking: Bool) {
        oneShotTimeoutTask?.cancel()
        oneShotTimeoutTask = nil
        if !keepTracking && !isTracking {
            manager.stopUpdatingLocation()
        }
        let waiters = oneShotContinuations
        oneShotContinuations.removeAll()
        for w in waiters { w.resume(returning: location) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorizationStatus = status
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                self.manager.requestLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.filter({ $0.horizontalAccuracy >= 0 }).last else { return }
        Task { @MainActor in
            self.currentLocation = latest
            if !self.oneShotContinuations.isEmpty && abs(latest.timestamp.timeIntervalSinceNow) <= 12 && latest.horizontalAccuracy <= 30 {
                self.finishOneShot(with: latest, keepTracking: self.isTracking)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        Task { @MainActor in
            if !self.oneShotContinuations.isEmpty {
                self.finishOneShot(with: self.currentLocation, keepTracking: self.isTracking)
            }
        }
    }
}

// MARK: - Voice Quick-Fill Helper (Swedish & Polish Tree Dictation)

@MainActor
final class TreeVoiceHelper: ObservableObject {
    @Published private(set) var isListening = false
    @Published private(set) var liveTranscript = ""
    @Published private(set) var errorText: String?

    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var silenceTimer: Task<Void, Never>?

    func toggleListening(localeIdentifier: String, onFinished: @escaping (String) -> Void) {
        if isListening {
            stopListening(onFinished: onFinished)
        } else {
            startListening(localeIdentifier: localeIdentifier, onFinished: onFinished)
        }
    }

    func startListening(localeIdentifier: String, onFinished: @escaping (String) -> Void) {
        errorText = nil
        liveTranscript = ""

        SFSpeechRecognizer.requestAuthorization { [weak self] auth in
            Task { @MainActor in
                guard let self else { return }
                guard auth == .authorized else {
                    self.errorText = "Taligenkänning ej tillåten i iOS-inställningar."
                    return
                }
                self.beginEngine(localeIdentifier: localeIdentifier, onFinished: onFinished)
            }
        }
    }

    private func beginEngine(localeIdentifier: String, onFinished: @escaping (String) -> Void) {
        stopAudioOnly()

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            errorText = "Kunde inte starta mikrofon: \(error.localizedDescription)"
            return
        }

        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))
            ?? SFSpeechRecognizer(locale: Locale(identifier: "sv-SE"))
        guard let recognizer, recognizer.isAvailable else {
            errorText = "Taligenkänning inte tillgänglig."
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.contextualStrings = [
            "Skogsek", "Ask", "Skogslind", "Skogslönn", "Bok", "Tall", "Gran", "Skogsalm",
            "Klibbal", "Asp", "Sälg", "Oxel", "Vårtbjörk", "Avenbok", "Hästkastanj", "Rönn",
            "omkrets", "stamomkrets", "levande", "dött stående", "dött liggande",
            "inga hål", "ingångshål", "akut", "snart", "framtida", "vitalitet",
            "dąb", "jesion", "lipa", "klon", "buk", "sosna", "świerk", "brzoza", "wiąz", "olcha", "obwód"
        ]
        self.recognitionRequest = request

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
            isListening = true
        } catch {
            errorText = "Ljudmotor kunde inte starta."
            stopAudioOnly()
            return
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let result {
                    self.liveTranscript = result.bestTranscription.formattedString
                    self.resetSilenceTimer(onFinished: onFinished)
                    if result.isFinal {
                        self.stopListening(onFinished: onFinished)
                    }
                }
                if error != nil && self.isListening {
                    self.stopListening(onFinished: onFinished)
                }
            }
        }
    }

    private func resetSilenceTimer(onFinished: @escaping (String) -> Void) {
        silenceTimer?.cancel()
        silenceTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.0))
            guard let self, self.isListening else { return }
            self.stopListening(onFinished: onFinished)
        }
    }

    func stopListening(onFinished: @escaping (String) -> Void) {
        let final = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        stopAudioOnly()
        isListening = false
        if !final.isEmpty {
            onFinished(final)
        }
    }

    private func stopAudioOnly() {
        silenceTimer?.cancel()
        silenceTimer = nil
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Parse Spoken Tree Attributes (Swedish + Polish)

    private static let polishToSwedishTree: [(String, String)] = [
        ("dąb", "Skogsek"), ("dębu", "Skogsek"), ("dęby", "Skogsek"),
        ("jesion", "Ask"),
        ("lipa", "Skogslind"), ("lipę", "Skogslind"),
        ("klon", "Skogslönn"),
        ("buk", "Bok"),
        ("sosna", "Tall"), ("sosnę", "Tall"),
        ("świerk", "Gran"),
        ("brzoza", "Vårtbjörk"), ("brzozę", "Vårtbjörk"),
        ("wiąz", "Skogsalm"),
        ("olcha", "Klibbal"), ("olsza", "Klibbal"),
        ("osika", "Asp"),
        ("wierzba", "Sälg"), ("iwa", "Sälg"),
        ("grab", "Avenbok"),
        ("jarząb", "Rönn"), ("jarzębina", "Rönn"),
        ("kasztanowiec", "Hästkastanj"),
        ("jabłoń", "Vildapel"),
        ("modrzew", "Lärk"),
        ("cis", "Idegran"),
        ("leszczyna", "Hassel"),
        ("głóg", "Hagtornar")
    ]

    static func applyVoiceTranscript(_ text: String, to draft: inout TreeDraft, taxa: [TreeTaxon]) {
        let lower = text.lowercased()
        draft.rawVoiceTranscript = text

        // 1. Species (exact Swedish taxon list match first, then Polish aliases)
        let sortedTaxa = taxa.sorted { $0.artnamn.count > $1.artnamn.count }
        if let matched = sortedTaxa.first(where: { lower.contains($0.artnamn.lowercased()) }) {
            draft.species = matched.artnamn
            draft.scientificName = matched.scientificName
        } else if let shortSv = [
            ("ek", "Skogsek"), ("lind", "Skogslind"), ("lönn", "Skogslönn"),
            ("alm", "Skogsalm"), ("björk", "Vårtbjörk")
        ].first(where: { lower.range(of: #"\b"# + $0.0 + #"\b"#, options: .regularExpression) != nil }) {
            if let t = taxa.first(where: { $0.artnamn.caseInsensitiveCompare(shortSv.1) == .orderedSame }) {
                draft.species = t.artnamn
                draft.scientificName = t.scientificName
            }
        } else if let pl = polishToSwedishTree.first(where: { lower.contains($0.0) }) {
            if let t = taxa.first(where: { $0.artnamn.caseInsensitiveCompare(pl.1) == .orderedSame }) {
                draft.species = t.artnamn
                draft.scientificName = t.scientificName
            }
        }

        // 2. Stem circumference (cm): e.g. "omkrets 350", "350 cm", "obwód 340", or standalone 3-digit number 100..999
        if let m = firstInt(in: lower, pattern: #"(?:omkrets|stamomkrets|obw[oó]d)\s*(\d{2,4})"#)
            ?? firstInt(in: lower, pattern: #"(\d{3,4})\s*(?:cm|centimeter|centymetr)"#)
            ?? firstInt(in: lower, pattern: #"\b([1-9]\d{2})\b"#) {
            draft.stemCircumferenceCm = m
        }

        // 3. Vitality %
        if let vit = firstInt(in: lower, pattern: #"(?:vitalitet|witalno[sś][cć])\s*(\d{1,3})"#)
            ?? firstInt(in: lower, pattern: #"(\d{1,3})\s*(?:%|procent)"#) {
            draft.vitalityPercent = min(100, max(0, vit))
        }

        // 4. Tree status
        if lower.contains("dött liggande") || lower.contains("martwe leż") || lower.contains("leżące") {
            draft.treeStatus = "Dött liggande"
        } else if lower.contains("dött stående") || lower.contains("dött") || lower.contains("martwe") || lower.contains("such") {
            draft.treeStatus = "Dött stående"
        } else if lower.contains("saknas") || lower.contains("brak drzewa") {
            draft.treeStatus = "Träd saknas"
        } else if lower.contains("levande") || lower.contains("żywe") {
            draft.treeStatus = "Levande"
        }

        // 5. Hollow stage
        if lower.contains("inga hål") || lower.contains("bez dziupli") || lower.contains("brak dziupli") {
            draft.hollowStage = "Inga hål synliga"
        } else if lower.contains("30") && (lower.contains("hål") || lower.contains("dziupl")) {
            draft.hollowStage = "Ingångshål >= 30 cm i diameter"
        } else if (lower.contains("20") || lower.contains("25")) && (lower.contains("hål") || lower.contains("dziupl")) {
            draft.hollowStage = "Ingångshål 20-29 cm i diameter"
        } else if (lower.contains("10") || lower.contains("15")) && (lower.contains("hål") || lower.contains("dziupl")) {
            draft.hollowStage = "Ingångshål 10-19 cm i diameter"
        } else if lower.contains("litet hål") || lower.contains("mała dziupla") || lower.contains("hål") || lower.contains("dziupl") {
            draft.hollowStage = "Ingångshål <10 cm i diameter"
        }

        // 6. Management need
        if lower.contains("akut") || lower.contains("pilne") {
            draft.managementNeed = "Akut (inom 2 år)"
        } else if lower.contains("snart") || lower.contains("wkrótce") {
            draft.managementNeed = "Snart (inom 3 -10 år)"
        } else if lower.contains("framtida") || lower.contains("przyszł") {
            draft.managementNeed = "Framtida (>10 år)"
        } else if lower.contains("inget behov") || lower.contains("brak potrzeb") {
            draft.managementNeed = "Inget"
        }

        // Keep raw transcript in private comment if empty so nothing spoken is lost
        if draft.privateComment.isEmpty {
            draft.privateComment = "Röst: \(text)"
        }
    }

    private static func firstInt(in text: String, pattern: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else { return nil }
        let str = ns.substring(with: match.range(at: 1))
        return Int(str)
    }
}
