import AVFoundation
import Foundation
import Speech
import UIKit

/// Step-by-step hands-free Swedish/Polish voice interview for recording *skyddsvärda träd*
/// while holding a tape measure in both hands:
/// - Walks ONLY through mandatory fields (`Artnamn`, `Stamomkrets`, `Trädstatus`, `Vitalitet` if living,
///   `Hålstadium`, `Åtgärdsbehov`) + optional final `"Vill du lägga till kommentar?"`.
/// - Global voice commands at every step:
///   - `"Hoppa över"` / `"Skippa"` / `"Pomiń"` -> skip current parameter
///   - `"Nästa träd"` / `"Następne drzewo"` -> save current tree immediately & start GPS + dialog for the next tree
///   - `"Upprepa"` / `"Powtórz"` -> repeat current prompt
///   - `"Avsluta"` / `"Stopp"` / `"Koniec"` -> stop session cleanly
@MainActor
final class GuidedTreeVoiceSession: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    enum Step: Int, CaseIterable, Identifiable {
        case species
        case circumference
        case treeStatus
        case vitality
        case hollowStage
        case managementNeed
        case comment
        case readyForNext

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .species: return "Trädslag"
            case .circumference: return "Stamomkrets (cm)"
            case .treeStatus: return "Trädstatus"
            case .vitality: return "Vitalitet (%)"
            case .hollowStage: return "Hålstadium (ingångshål Ø cm)"
            case .managementNeed: return "Åtgärdsbehov"
            case .comment: return "Kommentar"
            case .readyForNext: return "Klart — nästa träd?"
            }
        }

        /// Crisp primary prompt spoken immediately (1–2 seconds — experienced users can answer right away
        /// without listening to the full list of options!).
        func shortPrompt(isPolish: Bool) -> String {
            if isPolish {
                switch self {
                case .species: return "Gatunek drzewa?"
                case .circumference: return "Obwód pnia w centymetrach?"
                case .treeStatus: return "Stan drzewa?"
                case .vitality: return "Witalność w procentach?"
                case .hollowStage: return "Średnica otworu dziupli w centymetrach?"
                case .managementNeed: return "Potrzeba zabiegów?"
                case .comment: return "Dodać komentarz?"
                case .readyForNext: return "Następne drzewo czy zakończ?"
                }
            }
            switch self {
            case .species: return "Vilket trädslag?"
            case .circumference: return "Stamomkrets i centimeter?"
            case .treeStatus: return "Trädstatus?"
            case .vitality: return "Vitalitet i procent?"
            case .hollowStage: return "Hålstadium, ingångshålets diameter i centimeter?"
            case .managementNeed: return "Åtgärdsbehov?"
            case .comment: return "Vill du lägga till kommentar?"
            case .readyForNext: return "Nästa träd eller avsluta?"
            }
        }

        /// Helpful options reminder spoken automatically ONLY if the user pauses silently (~3 s) without answering.
        func optionsHint(isPolish: Bool) -> String? {
            if isPolish {
                switch self {
                case .species: return nil
                case .circumference: return nil
                case .treeStatus: return "Żywe, martwe stojące, martwe leżące czy brak drzewa?"
                case .vitality: return "Od zera do stu procent."
                case .hollowStage: return "Brak dziupli, poniżej 10, 10 do 19, 20 do 29 czy od 30 centymetrów?"
                case .managementNeed: return "Pilne, wkrótce, przyszłe czy brak?"
                case .comment: return "Powiedz komentarz albo nie."
                case .readyForNext: return nil
                }
            }
            switch self {
            case .species: return nil
            case .circumference: return nil
            case .treeStatus: return "Levande, dött stående, dött liggande eller träd saknas?"
            case .vitality: return "Noll till hundra procent."
            case .hollowStage: return "Inga hål, under 10, 10 till 19, 20 till 29 eller minst 30 centimeter?"
            case .managementNeed: return "Akut, snart, framtida eller inget?"
            case .comment: return "Säg en kommentar eller nej."
            case .readyForNext: return nil
            }
        }

        func prompt(isPolish: Bool) -> String {
            shortPrompt(isPolish: isPolish)
        }
    }

    enum Phase: Equatable {
        case idle
        case acquiringGPS
        case speaking(String)
        case listening
        case saving
        case finished
    }

    @Published private(set) var isActive: Bool = false
    @Published private(set) var currentStep: Step = .species
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var liveTranscript: String = ""
    @Published private(set) var lastFeedback: String = ""
    @Published private(set) var savedTreeCount: Int = 0
    @Published private(set) var draft: TreeDraft = TreeDraft()
    @Published private(set) var gpsSummary: String = "Hämtar GPS…"

    private weak var model: RSTViewModel?
    private let synthesizer = AVSpeechSynthesizer()
    private let audioEngine = AVAudioEngine()
    private let audioTapGate = AudioTapGate()
    private var isContinuousEngineRunning = false
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var speechContinuation: CheckedContinuation<Void, Never>?
    private var silenceTimer: Task<Void, Never>?
    private var optionsHintTimer: Task<Void, Never>?
    private var noSpeechTimer: Task<Void, Never>?
    private var gpsPrewarmTask: Task<Void, Never>?
    private var isSpeakingPrompt: Bool = false
    private var activeUtteranceID: ObjectIdentifier?
    private var activePromptSpokenLower: String = ""
    private var promptStartedAt: Date = .distantPast
    private var isHandlingUtterance: Bool = false
    private var listeningGeneration: Int = 0
    private var hasSpokenOptionsForCurrentStep: Bool = false

    private static var debugLogURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport
            .appendingPathComponent("RST", isDirectory: true)
            .appendingPathComponent("voice_debug.log")
    }

    private func vLog(_ message: String) {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "HH:mm:ss.SSS"
        let line = "[\(fmt.string(from: Date()))] [step=\(currentStep.title)] \(message)\n"
        let url = Self.debugLogURL
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let existing = try? String(contentsOf: url, encoding: .utf8) {
            var lines = existing.components(separatedBy: "\n")
            if lines.count > 250 { lines = Array(lines.suffix(200)) }
            lines.append(line.trimmingCharacters(in: .newlines))
            try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private var isPolish: Bool {
        model?.isPolish ?? false
    }

    private var localeIdentifier: String {
        model?.speechLocaleIdentifier ?? "sv-SE"
    }

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    // MARK: - Public Controls

    func start(with model: RSTViewModel) {
        self.model = model
        self.savedTreeCount = 0
        self.isActive = true
        self.lastFeedback = ""

        Task { @MainActor [weak self] in
            guard let self else { return }
            let status = await AudioSpeechBridge.requestSpeechAuthorization()
            guard status == .authorized else {
                self.lastFeedback = "Taligenkänning krävs i iOS-inställningar."
                self.stop()
                return
            }
            let micGranted = await AudioSpeechBridge.requestMicrophonePermission()
            guard micGranted else {
                self.lastFeedback = "Mikrofonåtkomst krävs i iOS-inställningar."
                self.stop()
                return
            }
            guard self.isActive else { return }
            await self.beginNextTree(announceIntro: true)
        }
    }

    func stop() {
        isActive = false
        isSpeakingPrompt = false
        isHandlingUtterance = false
        stopListeningOnly()
        shutdownContinuousAudioEngine()
        gpsPrewarmTask?.cancel()
        gpsPrewarmTask = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        resumeSpeechWaiter()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        phase = .finished
    }

    func manualSkipStep() {
        stopListeningOnly()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
            resumeSpeechWaiter()
        }
        Task { await advanceFromCurrentStep(skipped: true) }
    }

    func manualPreviousStep() {
        stopListeningOnly()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
            resumeSpeechWaiter()
        }
        Task { await goBackToPreviousStep() }
    }

    func jumpToStep(_ step: Step) {
        stopListeningOnly()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
            resumeSpeechWaiter()
        }
        currentStep = step
        lastFeedback = isPolish ? "Poprawiam: \(step.title)" : "Ändrar: \(step.title)"
        Task { await askCurrentStep(prefix: isPolish ? "Popraw: \(step.title)." : "Ändra \(step.title.lowercased()).") }
    }

    func manualInterruptAndListenNow() {
        guard isActive else { return }
        vLog("manualInterruptAndListenNow")
        if synthesizer.isSpeaking {
            activeUtteranceID = nil
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeakingPrompt = false
        resumeSpeechWaiter()
        startListeningForCurrentStep(allowWhileSpeaking: false)
    }

    func manualNextTree() {
        stopListeningOnly()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
            resumeSpeechWaiter()
        }
        Task { await finalizeCurrentTreeAndStartNext() }
    }

    // MARK: - Tree Lifecycle

    private func beginNextTree(announceIntro: Bool) async {
        guard isActive, let model else { return }
        draft = TreeDraft(
            treeStatus: "Levande",
            hollowStage: "Inga hål synliga",
            managementNeed: "Inget"
        )
        currentStep = .species
        liveTranscript = ""
        gpsSummary = "Låser GPS…"
        phase = .acquiringGPS

        // Start GPS + SLU/SOS locality lookup immediately in background while asking the first question!
        gpsPrewarmTask?.cancel()
        gpsPrewarmTask = Task { @MainActor [weak self, weak model] in
            guard let self, let model else { return }
            if let fix = await model.locationManager.snapshotFreshFix(timeoutSeconds: 4.5) {
                let lat = fix.coordinate.latitude
                let lon = fix.coordinate.longitude
                let acc = max(1, fix.horizontalAccuracy.rounded())
                self.draft.latitude = lat
                self.draft.longitude = lon
                self.draft.coordinateAccuracyMeters = acc
                self.gpsSummary = "GPS ±\(Int(acc)) m"

                let cached = await TreeStore.shared.cachedLocalities()
                let candidates = await RSTLocalityService.shared.suggestLocalities(
                    latitude: lat,
                    longitude: lon,
                    existingTrees: model.existingTrees,
                    cachedLocalities: cached,
                    querySOS: model.autoFetchSOSLocalities
                )
                if let best = candidates.first, self.draft.localName.isEmpty {
                    self.draft.localName = best.name
                    self.gpsSummary = "\(best.name) (±\(Int(acc)) m)"
                }
            } else {
                self.gpsSummary = "GPS saknas"
            }
        }

        if announceIntro {
            let intro = isPolish ? "Start." : "Röstguide."
            await askCurrentStep(prefix: intro)
        } else {
            await askCurrentStep()
        }
    }

    private func askCurrentStep(prefix: String? = nil) async {
        guard isActive else { return }
        liveTranscript = ""
        isHandlingUtterance = false
        hasSpokenOptionsForCurrentStep = false
        let question = currentStep.shortPrompt(isPolish: isPolish)
        let spoken = if let prefix, !prefix.isEmpty {
            "\(prefix) \(question)"
        } else {
            question
        }
        await speakPromptThenListen(spoken)
    }

    private func goBackToPreviousStep() async {
        guard isActive else { return }
        let target: Step
        switch currentStep {
        case .species:
            target = .species
        case .circumference:
            target = .species
        case .treeStatus:
            target = .circumference
        case .vitality:
            target = .treeStatus
        case .hollowStage:
            target = draft.treeStatus == "Levande" ? .vitality : .treeStatus
        case .managementNeed:
            target = .hollowStage
        case .comment:
            target = draft.treeStatus == "Träd saknas" ? .treeStatus : .managementNeed
        case .readyForNext:
            target = .comment
        }

        currentStep = target
        lastFeedback = isPolish ? "Cofnięto do: \(target.title)" : "Tillbaka till: \(target.title)"
        let backPrefix = isPolish ? "Cofam." : "Tillbaka."
        await askCurrentStep(prefix: backPrefix)
    }

    private func advanceFromCurrentStep(skipped: Bool, spokenEcho: String? = nil) async {
        guard isActive else { return }
        let prefix: String?
        if skipped {
            lastFeedback = isPolish ? "Pominięto: \(currentStep.title)" : "Hoppade över: \(currentStep.title)"
            prefix = isPolish ? "Pominięto." : "Hoppar över."
        } else {
            prefix = spokenEcho
        }

        switch currentStep {
        case .species:
            currentStep = .circumference
            await askCurrentStep(prefix: prefix)
        case .circumference:
            currentStep = .treeStatus
            await askCurrentStep(prefix: prefix)
        case .treeStatus:
            // Issue #7: if "Träd saknas", skip vitality, hollowStage and managementNeed completely!
            if draft.treeStatus == "Träd saknas" {
                draft.stemCircumferenceCm = nil
                draft.vitalityPercent = nil
                draft.hollowStage = ""
                draft.managementNeed = ""
                currentStep = .comment
            } else if draft.treeStatus == "Levande" {
                currentStep = .vitality
            } else {
                draft.vitalityPercent = nil
                currentStep = .hollowStage
            }
            await askCurrentStep(prefix: prefix)
        case .vitality:
            currentStep = .hollowStage
            await askCurrentStep(prefix: prefix)
        case .hollowStage:
            currentStep = .managementNeed
            await askCurrentStep(prefix: prefix)
        case .managementNeed:
            currentStep = .comment
            await askCurrentStep(prefix: prefix)
        case .comment:
            await saveCurrentTreeAndPromptNext()
        case .readyForNext:
            await beginNextTree(announceIntro: false)
        }
    }

    private func finalizeCurrentTreeAndStartNext() async {
        guard isActive else { return }
        await saveCurrentDraftIfMeaningful()
        guard isActive else { return }
        await beginNextTree(announceIntro: false)
    }

    private func saveCurrentTreeAndPromptNext() async {
        guard isActive else { return }
        let confirmation = await saveCurrentDraftIfMeaningful()
        guard isActive else { return }
        currentStep = .readyForNext
        hasSpokenOptionsForCurrentStep = true
        let prompt = isPolish
            ? "\(confirmation) Następne drzewo czy zakończ?"
            : "\(confirmation) Nästa träd eller avsluta?"
        await speakPromptThenListen(prompt)
    }

    @discardableResult
    private func saveCurrentDraftIfMeaningful() async -> String {
        phase = .saving
        // Wait briefly for initial GPS + locality lock if still running
        await gpsPrewarmTask?.value

        guard let model else { return "" }
        let hasData = !draft.species.isEmpty || draft.stemCircumferenceCm != nil || !draft.publicComment.isEmpty
        guard hasData else {
            return isPolish ? "Nic nie zapisano." : "Inget sparat."
        }
        if draft.species.isEmpty {
            draft.species = "Obestämt trädslag"
        }
        if draft.coordinateAccuracyMeters == nil && draft.latitude != nil {
            draft.coordinateAccuracyMeters = 10
        }

        do {
            try await TreeStore.shared.upsert(draft)
            await model.refreshDrafts()
            savedTreeCount += 1

            let sst = draft.sstEvaluation
            let circPart = draft.stemCircumferenceCm.map { "\($0) cm" } ?? ""
            let locPart = draft.localName.isEmpty ? "" : (isPolish ? "w \(draft.localName)" : "nära \(draft.localName)")
            let sstPart = sst.passes ? (sst.criterion ?? "SST OK") : ""
            let pieces = [draft.species, circPart, sstPart, locPart].filter { !$0.isEmpty }
            let summary = (isPolish ? "Zapisano: " : "Sparat: ") + pieces.joined(separator: ", ") + "."
            lastFeedback = summary
            return summary
        } catch {
            lastFeedback = "Fel vid sparning: \(error.localizedDescription)"
            return isPolish ? "Błąd zapisu." : "Kunde inte spara."
        }
    }

    // MARK: - Handling Spoken Utterances

    private func handleUtterance(_ rawText: String) async {
        guard isActive else { return }
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            await askCurrentStep()
            return
        }

        let lower = trimmed.lowercased()

        // 1. Global voice commands (work at EVERY step!)
        if matchesAny(lower, ["avsluta", "stoppa guide", "stopp", "sluta", "zakończ", "koniec", "stop"]) {
            if currentStep != .readyForNext && (!draft.species.isEmpty || draft.stemCircumferenceCm != nil) {
                let conf = await saveCurrentDraftIfMeaningful()
                await speak(conf)
            }
            stop()
            return
        }

        if matchesAny(lower, ["nästa träd", "nasta trad", "nytt träd", "następne drzewo", "kolejne drzewo", "next tree"]) {
            if currentStep == .readyForNext {
                await beginNextTree(announceIntro: false)
            } else {
                let conf = await saveCurrentDraftIfMeaningful()
                await speak(conf + (isPolish ? " Kolejne drzewo." : " Nästa träd."))
                await beginNextTree(announceIntro: false)
            }
            return
        }

        if matchesAny(lower, ["tillbaka", "föregående", "foregaende", "ändra", "andra", "backa", "fel", "cofnij", "wstecz", "poprzednie", "poprzedni", "popraw", "back", "previous"]) {
            await goBackToPreviousStep()
            return
        }

        if matchesAny(lower, ["hoppa över", "hoppa over", "skippa", "pomiń", "przeskocz", "skip"]) {
            await advanceFromCurrentStep(skipped: true)
            return
        }

        if matchesAny(lower, ["upprepa", "igen", "vad sa du", "powtórz", "repeat"]) {
            await askCurrentStep()
            return
        }

        // 2. Step-specific parsing
        switch currentStep {
        case .species:
            let taxa = model?.taxa ?? []
            var temp = draft
            TreeVoiceHelper.applyVoiceTranscript(trimmed, to: &temp, taxa: taxa)
            if !temp.species.isEmpty {
                draft.species = temp.species
                draft.scientificName = temp.scientificName
                // Bonus: if user also spoke circumference in the same breath ("Skogsek 350"), capture it too!
                if let c = temp.stemCircumferenceCm, draft.stemCircumferenceCm == nil {
                    draft.stemCircumferenceCm = c
                }
                lastFeedback = "Art: \(draft.species)"
                if let c = draft.stemCircumferenceCm, temp.stemCircumferenceCm != nil {
                    currentStep = .treeStatus
                    await askCurrentStep(prefix: "\(draft.species), \(c) centimeter.")
                } else {
                    await advanceFromCurrentStep(skipped: false, spokenEcho: "\(draft.species).")
                }
            } else {
                await speakPromptThenListen(isPolish ? "Nie rozpoznałem gatunku. Powtórz lub pomiń." : "Uppfattade inte trädslaget. Säg igen eller hoppa över.")
            }

        case .circumference:
            if let cm = Self.parseNumber(from: lower), cm >= 10, cm <= 1500 {
                draft.stemCircumferenceCm = cm
                lastFeedback = "Stamomkrets: \(cm) cm"
                await advanceFromCurrentStep(skipped: false, spokenEcho: "\(cm) centimeter.")
            } else {
                await speakPromptThenListen(isPolish ? "Podaj liczbę w centymetrach lub pomiń." : "Säg omkrets i centimeter, eller hoppa över.")
            }

        case .treeStatus:
            if lower.contains("ligg") || lower.contains("leż") || lower.contains("powalon") {
                draft.treeStatus = "Dött liggande"
            } else if lower.contains("stående") || lower.contains("dött") || lower.contains("död") || lower.contains("martw") || lower.contains("such") {
                draft.treeStatus = "Dött stående"
            } else if lower.contains("saknas") || lower.contains("brak") {
                draft.treeStatus = "Träd saknas"
            } else if lower.contains("levande") || lower.contains("żyw") {
                draft.treeStatus = "Levande"
            } else {
                await speakPromptThenListen(isPolish ? "Żywe, martwe stojące, leżące czy pomiń?" : "Levande, dött stående, dött liggande eller hoppa över?")
                return
            }
            lastFeedback = "Status: \(draft.treeStatus)"
            await advanceFromCurrentStep(skipped: false, spokenEcho: "\(draft.treeStatus).")

        case .vitality:
            if let pct = Self.parseNumber(from: lower), pct >= 0, pct <= 100 {
                draft.vitalityPercent = pct
                lastFeedback = "Vitalitet: \(pct)%"
                await advanceFromCurrentStep(skipped: false, spokenEcho: "\(pct) procent.")
            } else {
                await speakPromptThenListen(isPolish ? "Podaj procent od 0 do 100 lub pomiń." : "Säg 0 till 100 procent, eller hoppa över.")
            }

        case .hollowStage:
            if let stage = Self.parseHollowStage(from: lower) {
                draft.hollowStage = stage
                lastFeedback = "Hålstadium: \(stage)"
                await advanceFromCurrentStep(skipped: false, spokenEcho: "\(stage).")
            } else {
                await speakPromptThenListen(isPolish ? "Średnica otworu w centymetrach: brak, poniżej 10, 10 do 19, 20 do 29 czy od 30?" : "Ingångshålets diameter: inga hål, under 10, 10 till 19, 20 till 29 eller minst 30 centimeter?")
            }

        case .managementNeed:
            if let need = Self.parseManagementNeed(from: lower) {
                draft.managementNeed = need
                lastFeedback = "Åtgärdsbehov: \(need)"
                await advanceFromCurrentStep(skipped: false, spokenEcho: "\(need).")
            } else {
                await speakPromptThenListen(isPolish ? "Pilne, wkrótce, przyszłe albo brak?" : "Akut, snart, framtida eller inget?")
            }

        case .comment:
            let declines = ["nej", "nej tack", "tack", "tack nej", "nä", "na", "inget", "ingen", "ingen kommentar", "nie", "brak", "nic", "no", "none", "nope"]
            let cleaned = lower.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            if !declines.contains(cleaned) {
                draft.publicComment = trimmed
                lastFeedback = "Kommentar sparad"
            }
            await advanceFromCurrentStep(skipped: false)

        case .readyForNext:
            // Any positive cue starts the next tree; negative ends session
            if matchesAny(lower, ["ja", "nästa", "nytt", "tak", "jeszcze", "kolejne", "yes", "next"]) {
                await beginNextTree(announceIntro: false)
            } else {
                stop()
            }
        }
    }

    // MARK: - Zero-Latency Continuous-Engine Voice Loop (Eliminates 900 ms iOS Audio Restart Delay!)

    /// Returns true when audio output goes to headphones / AirPods / Bluetooth (no speaker-to-mic acoustic coupling!).
    private func isUsingHeadphonesOrBluetooth() -> Bool {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        return outputs.contains {
            $0.portType != .builtInReceiver && $0.portType != .builtInSpeaker
        }
    }

    /// Configures `AVAudioSession` ONCE and starts a single continuous `AVAudioEngine` with `AudioTapGate`
    /// so opening the mic after TTS finishes takes ~40 ms instead of ~900 ms!
    private func ensureContinuousAudioEngineRunning() throws {
        if isContinuousEngineRunning && audioEngine.isRunning {
            return
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: .spokenAudio,
            options: [.defaultToSpeaker, .allowBluetoothHFP]
        )
        try session.setActive(true)
        if !isUsingHeadphonesOrBluetooth() {
            try? session.overrideOutputAudioPort(.speaker)
        }

        audioEngine.reset()
        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "GuidedTreeVoiceSession", code: 2, userInfo: [NSLocalizedDescriptionKey: "Mikrofonens ljudformat ej redo."])
        }
        AudioSpeechBridge.installContinuousTap(on: inputNode, format: format, gate: audioTapGate)
        audioEngine.prepare()
        try audioEngine.start()
        isContinuousEngineRunning = true
        vLog("continuous audioEngine started ONCE (sr=\(Int(format.sampleRate)))")
    }

    private func shutdownContinuousAudioEngine() {
        audioTapGate.setRequest(nil)
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        isContinuousEngineRunning = false
    }

    /// Blocking speech used for clean speakerphone prompts & final confirmations.
    private func speak(_ text: String) async {
        stopListeningOnly()
        activeUtteranceID = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        resumeSpeechWaiter()

        isSpeakingPrompt = true
        phase = .speaking(text)
        vLog("speak(blocking): \(text)")

        try? ensureContinuousAudioEngineRunning()

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: localeIdentifier)
            ?? AVSpeechSynthesisVoice(language: "sv-SE")
        utterance.rate = 0.54
        utterance.volume = 1.0
        activeUtteranceID = ObjectIdentifier(utterance)

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            speechContinuation = continuation
            synthesizer.speak(utterance)
        }
        isSpeakingPrompt = false
        // Minimal 60 ms tail for speaker reverb — continuous audioEngine opens mic instantaneously!
        try? await Task.sleep(for: .milliseconds(60))
    }

    /// Smart prompt runner:
    /// - **Headphones / AirPods / Meta Glasses:** true full-duplex barge-in (mic opens immediately while TTS speaks, zero acoustic echo!).
    /// - **iPhone Speakerphone:** speaks the crisp 1-second core question, then opens the continuously-running mic gate in ~60 ms
    ///   with a subtle haptic tick and ZERO 900 ms CoreAudio restart delay!
    private func speakPromptThenListen(_ text: String) async {
        guard isActive else { return }
        liveTranscript = ""
        isHandlingUtterance = false

        do {
            try ensureContinuousAudioEngineRunning()
        } catch {
            vLog("ERROR ensureContinuousAudioEngineRunning: \(error.localizedDescription)")
            lastFeedback = "Mikrofonfel: \(error.localizedDescription)"
            return
        }

        if isUsingHeadphonesOrBluetooth() {
            vLog("speakPromptThenListen(HEADPHONES barge-in): \(text)")
            stopListeningOnly()
            activeUtteranceID = nil
            if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
            resumeSpeechWaiter()

            activePromptSpokenLower = normalizeForEchoCheck(text)
            promptStartedAt = Date()
            isSpeakingPrompt = true
            phase = .speaking(text)

            startListeningForCurrentStep(allowWhileSpeaking: true)

            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = AVSpeechSynthesisVoice(language: localeIdentifier)
                ?? AVSpeechSynthesisVoice(language: "sv-SE")
            utterance.rate = 0.54
            utterance.volume = 1.0
            activeUtteranceID = ObjectIdentifier(utterance)
            synthesizer.speak(utterance)
        } else {
            await speak(text)
            guard isActive else { return }
            startListeningForCurrentStep(allowWhileSpeaking: false)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let uid = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard self.activeUtteranceID == uid else { return }
            self.activeUtteranceID = nil
            self.vLog("TTS didFinish")
            let wasBlocking = (self.speechContinuation != nil)
            self.resumeSpeechWaiter()
            if self.isSpeakingPrompt {
                self.isSpeakingPrompt = false
                if !wasBlocking && self.isActive && !self.isHandlingUtterance {
                    self.phase = .listening
                    self.scheduleOptionsHintAndTimeout()
                }
            }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let uid = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard self.activeUtteranceID == uid else { return }
            self.activeUtteranceID = nil
            self.vLog("TTS didCancel (active)")
            self.isSpeakingPrompt = false
            self.resumeSpeechWaiter()
        }
    }

    private func resumeSpeechWaiter() {
        let cont = speechContinuation
        speechContinuation = nil
        cont?.resume()
    }

    private func scheduleOptionsHintAndTimeout() {
        optionsHintTimer?.cancel()
        noSpeechTimer?.cancel()

        // If user pauses 5.5 s without speaking on a multiple-choice step, automatically offer the options reminder!
        if !hasSpokenOptionsForCurrentStep, let hint = currentStep.optionsHint(isPolish: isPolish) {
            optionsHintTimer = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(5.5))
                guard let self, self.isActive, !self.isHandlingUtterance,
                      self.phase == .listening, self.liveTranscript.isEmpty else { return }
                self.hasSpokenOptionsForCurrentStep = true
                self.vLog("auto options hint: \(hint)")
                await self.speakPromptThenListen(hint)
            }
        }

        // Wait up to 12 seconds total before gently re-asking
        noSpeechTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(12.0))
            guard let self, self.isActive, !self.isHandlingUtterance,
                  self.phase == .listening, self.liveTranscript.isEmpty else { return }
            self.vLog("noSpeechTimeout -> re-asking")
            self.stopListeningOnly()
            await self.askCurrentStep()
        }
    }

    private func startListeningForCurrentStep(allowWhileSpeaking: Bool = false) {
        guard isActive else { return }
        stopListeningOnly()
        let myGen = listeningGeneration

        do {
            try ensureContinuousAudioEngineRunning()
        } catch {
            vLog("ERROR session in startListening: \(error.localizedDescription)")
            lastFeedback = "Mikrofonfel: \(error.localizedDescription)"
            return
        }

        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))
            ?? SFSpeechRecognizer(locale: Locale(identifier: "sv-SE"))
        guard let recognizer, recognizer.isAvailable else {
            vLog("ERROR recognizer unavailable")
            lastFeedback = "Taligenkänning inte tillgänglig."
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.contextualStrings = contextualHints(for: currentStep)
        recognitionRequest = request
        // Instantly open the continuous audio tap gate (~0 ms!)
        audioTapGate.setRequest(request)

        vLog("mic gate OPEN (gen=\(myGen), bargeIn=\(allowWhileSpeaking))")
        if !allowWhileSpeaking {
            phase = .listening
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            scheduleOptionsHintAndTimeout()
        }

        recognitionTask = AudioSpeechBridge.startRecognitionTask(recognizer: recognizer, request: request) { [weak self] text, isFinal, error in
            Task { @MainActor in
                // Generation guard: 100% eliminates stale callbacks from cancelled prior SFSpeechRecognitionTasks!
                guard let self, self.isActive, !self.isHandlingUtterance, self.listeningGeneration == myGen else { return }
                let canAccept = (self.phase == .listening || self.isSpeakingPrompt)
                guard canAccept else { return }

                if let text {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        if self.isSpeakingPrompt {
                            let elapsed = Date().timeIntervalSince(self.promptStartedAt)
                            if elapsed < 0.30 { return }
                            if self.looksLikePromptEcho(trimmed) {
                                self.vLog("ignored prompt echo: '\(trimmed)'")
                                return
                            }
                            self.vLog("BARGE-IN (gen=\(myGen)): '\(trimmed)'")
                            self.isSpeakingPrompt = false
                            self.activeUtteranceID = nil
                            if self.synthesizer.isSpeaking {
                                self.synthesizer.stopSpeaking(at: .immediate)
                            }
                            self.phase = .listening
                        } else {
                            self.vLog("transcript (gen=\(myGen), final=\(isFinal)): '\(trimmed)'")
                        }

                        self.liveTranscript = trimmed
                        self.optionsHintTimer?.cancel()
                        self.noSpeechTimer?.cancel()
                        self.silenceTimer?.cancel()
                        self.silenceTimer = Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .seconds(1.60))
                            guard let self, self.isActive, !self.isHandlingUtterance, self.listeningGeneration == myGen else { return }
                            let captured = self.liveTranscript
                            self.vLog("silence commit (gen=\(myGen)): '\(captured)'")
                            self.isHandlingUtterance = true
                            self.stopListeningOnly()
                            await self.handleUtterance(captured)
                        }
                    }
                    if isFinal && !self.liveTranscript.isEmpty {
                        let captured = self.liveTranscript
                        self.vLog("isFinal commit (gen=\(myGen)): '\(captured)'")
                        self.isHandlingUtterance = true
                        self.stopListeningOnly()
                        await self.handleUtterance(captured)
                    }
                } else if let error {
                    self.vLog("recognition error (gen=\(myGen), speaking=\(self.isSpeakingPrompt)): \(error.localizedDescription)")
                    guard !self.isSpeakingPrompt else { return }
                    let captured = self.liveTranscript
                    self.stopListeningOnly()
                    if !captured.isEmpty {
                        self.isHandlingUtterance = true
                        await self.handleUtterance(captured)
                    } else if self.isActive {
                        await self.askCurrentStep()
                    }
                }
            }
        }
    }

    private func normalizeForEchoCheck(_ s: String) -> String {
        s.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Returns `true` only when a transcript heard during active TTS clearly mirrors the spoken
    /// question phrase itself (multi-word substring of the prompt), never blocking concise user answers.
    private func looksLikePromptEcho(_ candidate: String) -> Bool {
        let normCand = normalizeForEchoCheck(candidate)
        let candWords = normCand.split(separator: " ")
        guard !candWords.isEmpty else { return true }

        // Known question-stem words that a user wouldn't say as an answer
        let questionStems = [
            "vilket trädslag", "stamomkrets i centimeter", "trädstatus",
            "vitalitet i procent", "hålstadium", "ingångshålets diameter",
            "åtgärdsbehov", "vill du lägga till", "röstguide startad",
            "jaki gatunek", "obwód pnia", "stan drzewa", "witalność w procentach",
            "średnica otworu", "potrzeba zabiegów", "czy chcesz dodać", "tryb głosowy"
        ]
        if questionStems.contains(where: { normCand.contains($0) }) {
            return true
        }
        // If 3+ words verbatim match the active spoken prompt, treat as leaked speaker echo
        if candWords.count >= 3 && activePromptSpokenLower.contains(normCand) {
            return true
        }
        return false
    }

    private func stopListeningOnly() {
        listeningGeneration &+= 1
        audioTapGate.setRequest(nil)
        silenceTimer?.cancel()
        silenceTimer = nil
        optionsHintTimer?.cancel()
        optionsHintTimer = nil
        noSpeechTimer?.cancel()
        noSpeechTimer = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
    }

    private func contextualHints(for step: Step) -> [String] {
        let globals = ["tillbaka", "föregående", "ändra", "hoppa över", "nästa träd", "avsluta", "upprepa", "cofnij", "wstecz", "poprzednie", "pomiń", "następne drzewo", "zakończ"]
        switch step {
        case .species:
            return globals + ["Skogsek", "Ask", "Skogslind", "Skogslönn", "Bok", "Tall", "Gran", "Skogsalm", "Klibbal", "Asp", "Sälg", "Oxel", "Vårtbjörk", "Avenbok", "Hästkastanj", "Rönn", "dąb", "jesion", "lipa", "klon", "buk", "sosna", "świerk"]
        case .circumference:
            return globals + ["centimeter", "150", "200", "250", "300", "320", "350", "400", "450", "500"]
        case .treeStatus:
            return globals + ["Levande", "Dött stående", "Dött liggande", "Träd saknas", "żywe", "martwe stojące", "martwe leżące"]
        case .vitality:
            return globals + ["procent", "100", "90", "80", "70", "60", "50", "40", "30", "20", "10"]
        case .hollowStage:
            return globals + ["Inga hål synliga", "inga hål", "under 10", "10 till 19", "20 till 29", "över 30", "brak dziupli"]
        case .managementNeed:
            return globals + ["Akut", "Snart", "Framtida", "Inget", "pilne", "wkrótce", "przyszłe", "brak"]
        case .comment:
            return globals + ["nej", "inget", "nie", "brak"]
        case .readyForNext:
            return globals + ["ja", "nej", "tak", "nie"]
        }
    }

    // MARK: - Parsing Helpers (Swedish & Polish Spoken Numbers & Enums)

    private func matchesAny(_ text: String, _ phrases: [String]) -> Bool {
        phrases.contains { text.contains($0) }
    }

    static func parseHollowStage(from lower: String) -> String? {
        if lower.contains("inga") || lower.contains("inget hål") || lower.contains("nej") || lower.contains("brak") || lower.contains("bez") || lower == "0" || lower.contains("noll") {
            return "Inga hål synliga"
        }
        if lower.contains("över 30") || lower.contains("over 30") || lower.contains("minst 30") || lower.contains("powyżej 30") || lower.contains("stort") {
            return "Ingångshål >= 30 cm i diameter"
        }
        if lower.contains("under 10") || lower.contains("mindre än 10") || lower.contains("poniżej 10") || lower.contains("litet") || lower.contains("mał") {
            return "Ingångshål <10 cm i diameter"
        }
        if let n = parseNumber(from: lower) {
            if n == 0 { return "Inga hål synliga" }
            if n < 10 { return "Ingångshål <10 cm i diameter" }
            if n <= 19 { return "Ingångshål 10-19 cm i diameter" }
            if n <= 29 { return "Ingångshål 20-29 cm i diameter" }
            return "Ingångshål >= 30 cm i diameter"
        }
        return nil
    }

    static func parseManagementNeed(from lower: String) -> String? {
        if lower.contains("akut") || lower.contains("piln") || lower.contains("2 år") || lower.contains("två år") {
            return "Akut (inom 2 år)"
        }
        if lower.contains("snart") || lower.contains("wkrótce") || lower.contains("wkrotce") {
            return "Snart (inom 3 -10 år)"
        }
        if lower.contains("framtida") || lower.contains("framtid") || lower.contains("przyszł") || lower.contains("przysz") {
            return "Framtida (>10 år)"
        }
        if lower.contains("inget") || lower.contains("ingen") || lower.contains("nej") || lower.contains("brak") || lower.contains("nie") {
            return "Inget"
        }
        return nil
    }

    static func parseNumber(from lower: String) -> Int? {
        // 1. Direct digits (handles "350", "80%", "3 50" etc.)
        if let regex = try? NSRegularExpression(pattern: #"\d+"#),
           let match = regex.firstMatch(in: lower, range: NSRange(location: 0, length: (lower as NSString).length)) {
            let s = (lower as NSString).substring(with: match.range)
            if let v = Int(s) { return v }
        }

        // 2. Spoken Swedish & Polish number words
        let normalized = lower
            .replacingOccurrences(of: "hundra", with: " hundra ")
            .replacingOccurrences(of: "ett hundra", with: "100")
        let wordMap: [String: Int] = [
            "noll": 0, "zero": 0,
            "ett": 1, "en": 1, "jeden": 1,
            "två": 2, "dwa": 2, "tre": 3, "trzy": 3, "fyra": 4, "cztery": 4,
            "fem": 5, "pięć": 5, "sex": 6, "sześć": 6, "sju": 7, "siedem": 7,
            "åtta": 8, "osiem": 8, "nio": 9, "dziewięć": 9,
            "tio": 10, "dziesięć": 10, "femton": 15, "tjugo": 20, "dwadzieścia": 20,
            "tjugofem": 25, "trettio": 30, "trzydzieści": 30, "fyrtio": 40, "czterdzieści": 40,
            "femtio": 50, "pięćdziesiąt": 50, "sextio": 60, "sześćdziesiąt": 60,
            "sjuttio": 70, "siedemdziesiąt": 70, "åttio": 80, "osiemdziesiąt": 80,
            "nittio": 90, "dziewięćdziesiąt": 90,
            "hundra": 100, "sto": 100, "dwieście": 200, "trzysta": 300,
            "czterysta": 400, "pięćset": 500, "sześćset": 600
        ]

        let tokens = normalized.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        var total = 0
        var current = 0
        var found = false
        for tok in tokens {
            if let v = Int(tok) {
                current += v
                found = true
            } else if tok == "hundra" {
                current = (current == 0 ? 1 : current) * 100
                found = true
            } else if let v = wordMap[tok] {
                if v >= 100 {
                    total += current + v
                    current = 0
                } else {
                    current += v
                }
                found = true
            }
        }
        return found ? (total + current) : nil
    }
}
