import AppIntents
import Foundation

extension Notification.Name {
    static let rstStartGuidedVoiceDialog = Notification.Name("se.perun.rst.startGuidedVoiceDialog")
}

/// Survives cold-launch handoff when Siri opens RST to start the guided voice dialogue immediately.
final class RSTGuidedLaunchHandoff: @unchecked Sendable {
    static let shared = RSTGuidedLaunchHandoff()
    private let lock = NSLock()
    private var pending = false

    func markPending() {
        lock.lock()
        pending = true
        lock.unlock()
    }

    func consumePending() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let val = pending
        pending = false
        return val
    }
}

/// Siri AppIntent: "Hej Siri, rapportera skyddsvärda träd" / "Hej Siri, logga träd i RST"
/// Opens RST directly into the hands-free Röstguide tree interview!
struct StartGuidedTreeDialogIntent: AppIntent {
    static let title: LocalizedStringResource = "Rapportera skyddsvärda träd"
    static let description = IntentDescription(
        "Öppnar röstguiden i RST och leder dig genom obligatoriska parametrar för skyddsvärda träd."
    )
    static let openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        RSTGuidedLaunchHandoff.shared.markPending()
        await MainActor.run {
            NotificationCenter.default.post(name: .rstStartGuidedVoiceDialog, object: nil)
        }
        return .result()
    }
}

struct RSTShortcuts: AppShortcutsProvider {
    static let shortcutTileColor: ShortcutTileColor = .lime

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartGuidedTreeDialogIntent(),
            phrases: [
                "Rapportera \(.applicationName)",
                "Rapportera i \(.applicationName)",
                "Starta röstguide i \(.applicationName)",
                "Logga i \(.applicationName)",
                "Logga träd i \(.applicationName)"
            ],
            shortTitle: "Rapportera skyddsvärda träd",
            systemImageName: "tree.fill"
        )
    }
}
