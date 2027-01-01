import SwiftUI

struct GuidedTreeVoiceSheet: View {
    @ObservedObject var model: RSTViewModel
    @ObservedObject var session: GuidedTreeVoiceSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                // Header status + GPS + saved counter
                HStack {
                    Label(session.gpsSummary, systemImage: "location.fill")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(.secondarySystemGroupedBackground), in: Capsule())

                    Spacer()

                    if session.savedTreeCount > 0 {
                        Label("\(session.savedTreeCount) sparade", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                }

                // Step progress bar
                VStack(spacing: 6) {
                    ProgressView(value: Double(session.currentStep.rawValue + 1), total: Double(GuidedTreeVoiceSession.Step.allCases.count))
                        .tint(Color(red: 0.13, green: 0.42, blue: 0.27))

                    Text("Steg \(session.currentStep.rawValue + 1) av \(GuidedTreeVoiceSession.Step.allCases.count) · \(session.currentStep.title)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                // Active prompt + live mic visual (tap circle to interrupt speech & answer immediately!)
                VStack(spacing: 12) {
                    Button {
                        if case .speaking = session.phase {
                            session.manualInterruptAndListenNow()
                        }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(phaseColor.opacity(0.18))
                                .frame(width: 84, height: 84)
                            Image(systemName: phaseIcon)
                                .font(.system(size: 34, weight: .semibold))
                                .foregroundStyle(phaseColor)
                                .symbolEffect(.pulse, isActive: session.phase == .listening)
                        }
                    }
                    .buttonStyle(.plain)

                    Text(session.currentStep.prompt(isPolish: model.isPolish))
                        .font(.title3.weight(.bold))
                        .multilineTextAlignment(.center)

                    if let hint = session.currentStep.optionsHint(isPolish: model.isPolish) {
                        Text(hint)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    if !session.liveTranscript.isEmpty {
                        Text("”\(session.liveTranscript)”")
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    } else {
                        Text(phaseSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if !session.lastFeedback.isEmpty {
                        Text(session.lastFeedback)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(16)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))

                // Live summary of captured mandatory tree fields (tap any row to jump back & edit!)
                VStack(alignment: .leading, spacing: 6) {
                    summaryRow("Artnamn", value: session.draft.species.isEmpty ? "—" : session.draft.species, step: .species)
                    summaryRow("Stamomkrets", value: session.draft.stemCircumferenceCm.map { "\($0) cm" } ?? "—", step: .circumference)
                    summaryRow("Trädstatus", value: session.draft.treeStatus, step: .treeStatus)
                    if session.draft.treeStatus == "Levande" {
                        summaryRow("Vitalitet", value: session.draft.vitalityPercent.map { "\($0) %" } ?? "—", step: .vitality)
                    }
                    if session.draft.treeStatus != "Träd saknas" {
                        summaryRow("Hålstadium", value: session.draft.hollowStage, step: .hollowStage)
                        summaryRow("Åtgärdsbehov", value: session.draft.managementNeed, step: .managementNeed)
                    }
                    if !session.draft.publicComment.isEmpty {
                        summaryRow("Kommentar", value: session.draft.publicComment, step: .comment)
                    }
                }
                .padding(12)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))

                // Voice command hints + big fallback buttons
                Text("Röstkommandon: ”Tillbaka” · ”Hoppa över” · ”Nästa träd” · ”Upprepa” · ”Avsluta” (eller tryck på ett fält ovan)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                HStack(spacing: 8) {
                    Button {
                        session.manualPreviousStep()
                    } label: {
                        Label("Tillbaka", systemImage: "backward.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .disabled(session.currentStep == .species)

                    Button {
                        session.manualSkipStep()
                    } label: {
                        Label("Hoppa över", systemImage: "forward.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                }

                Button {
                    session.manualNextTree()
                } label: {
                    Label("Spara & nästa träd", systemImage: "tree.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)

                Spacer(minLength: 0)
            }
            .padding(18)
            .navigationTitle("Röstguide (handsfree)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Avsluta") {
                        session.stop()
                        dismiss()
                    }
                }
            }
            .onAppear {
                session.start(with: model)
            }
            .onDisappear {
                if session.isActive {
                    session.stop()
                }
            }
            .onChange(of: session.phase) { _, newPhase in
                if newPhase == .finished {
                    dismiss()
                }
            }
        }
    }

    private var phaseColor: Color {
        switch session.phase {
        case .listening: return .red
        case .speaking: return Color(red: 0.13, green: 0.42, blue: 0.27)
        case .saving: return .blue
        default: return .secondary
        }
    }

    private var phaseIcon: String {
        switch session.phase {
        case .listening: return "mic.fill"
        case .speaking: return "waveform"
        case .acquiringGPS: return "location.fill"
        case .saving: return "checkmark.circle.fill"
        default: return "mic.slash"
        }
    }

    private var phaseSubtitle: String {
        switch session.phase {
        case .listening: return model.isPolish ? "Słucham…" : "Lyssnar…"
        case .speaking: return model.isPolish ? "Pytam… (dotknij koła lub mów w słuchawkach)" : "Frågar… (tryck på ikonen eller svara direkt i hörlurar)"
        case .acquiringGPS: return model.isPolish ? "Łapię GPS…" : "Låser GPS…"
        case .saving: return model.isPolish ? "Zapisuję drzewo…" : "Sparar träd…"
        default: return ""
        }
    }

    private func summaryRow(_ label: String, value: String, step: GuidedTreeVoiceSession.Step) -> some View {
        let active = session.currentStep == step
        return Button {
            session.jumpToStep(step)
        } label: {
            HStack {
                Text(label)
                    .font(.caption.weight(active ? .bold : .regular))
                    .foregroundStyle(active ? Color.accentColor : .secondary)
                Spacer()
                Text(value)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
