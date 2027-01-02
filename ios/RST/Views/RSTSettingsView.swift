import SwiftUI

struct RSTSettingsView: View {
    @ObservedObject var model: RSTViewModel
    @State private var showTroubleshooting = false
    @State private var showClearConfirm = false
    @State private var backupURL: URL?
    @State private var diagEntries: [DiagnosticLiDARArchive.ArchivedScanSummary] = []
    @State private var loadingEntryID: URL?
    @State private var openedArchivedScan: (scan: CompletedLiDARScan, url: URL)?
    @State private var loadErrorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Artportalen Export (TSV / XLSX)") {
                    Picker("Koordinatsystem (Ost/Nord)", selection: $model.coordinateSystem) {
                        ForEach(TreeCoordinateSystem.allCases) { crs in
                            Text(crs.rawValue).tag(crs)
                        }
                    }

                    Button {
                        showTroubleshooting = true
                    } label: {
                        Label("Felsökning vid import (WGS84 / SWEREF / RT90)", systemImage: "info.circle")
                    }

                    Text("Standard är WGS84 med svenskt decimalkomma (matchar Geographic WGS 84 i Artportalen). RST publicerar aldrig direkt mot Artportalen.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Fält & Röstinmatning") {
                    Picker("Dikteringsspråk", selection: $model.speechLocaleIdentifier) {
                        Text("🇸🇪 Svenska (sv-SE)").tag("sv-SE")
                        Text("🇵🇱 Polski (pl-PL)").tag("pl-PL")
                    }
                    Toggle("Hämta lokaler från SLU SOS (Artportalen)", isOn: $model.autoFetchSOSLocalities)
                    Toggle("Mikrosnappning till befintligt träd (≤ 5 m)", isOn: $model.enableMicroSnap)
                    Toggle("Kräv uppfyllt SST-kriterium vid sparning", isOn: $model.enforceSSTValidation)
                }

                Section("LiDAR-skanner (diametergränser)") {
                    Toggle("Nedre diameterfilter aktivt", isOn: $model.lidarMinFilterEnabled)

                    if model.lidarMinFilterEnabled {
                        let circ = Int((model.lidarMinFilterDiameterCm * .pi).rounded())
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Minsta diameter")
                                Spacer()
                                Text("Ø \(Int(model.lidarMinFilterDiameterCm)) cm (~\(circ) cm omkrets)")
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                            }
                            Slider(value: $model.lidarMinFilterDiameterCm, in: 10...120, step: 2)
                        }

                        Button("Återställ standard (SST −20%: Ø 32 cm)") {
                            model.lidarMinFilterDiameterCm = 32.0
                        }
                        .font(.caption)
                    } else {
                        Text("Filtret är avstängt – LiDAR mäter fritt ned till Ø 10 cm (~31 cm omkrets).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    LabeledContent("Övre gräns (Kvilleken + 10%)", value: "Ø 490 cm (~1 540 cm)")
                        .font(.caption.monospacedDigit())
                }

                diagnosticSection

                Section("Säkerhetskopia & Rensning") {
                    if let backupURL {
                        ShareLink(item: backupURL) {
                            Label("Dela backup (JSON)", systemImage: "square.and.arrow.up")
                        }
                    } else {
                        Button {
                            Task { backupURL = try? await model.buildBackupJSONFile() }
                        } label: {
                            Label("Skapa backup (JSON)", systemImage: "externaldrive.badge.plus")
                        }
                    }

                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Label("Rensa alla sparade trädutkast", systemImage: "trash")
                    }
                    .disabled(model.drafts.isEmpty)
                }

                Section("Datakällor") {
                    Text("Befintliga träd: SLU publika ArcGIS-lager (Artportalen + f.d. Trädportalen).")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Lokalförslag: 1) Befintliga trädposter, 2) SLU Artdatabanken SOS WFS (dataProviderId=1), 3) SCB kommungränser (fallback).")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Artlista: TaxonList.csv (\(model.taxa.count) trädslag) + Artportalen Projekt: Skyddsvärda träd v1.2.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("Version & Build") {
                    LabeledContent("Build (Skyddsvärda Träd)", value: Self.appBuildLabel)
                        .font(.caption.monospaced())
                }

                Section {
                    PerunFooter()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Inställningar")
            .onAppear {
                diagEntries = DiagnosticLiDARArchive.listEntries()
            }
            .sheet(isPresented: Binding(
                get: { openedArchivedScan != nil },
                set: { if !$0 { openedArchivedScan = nil } }
            )) {
                if let opened = openedArchivedScan {
                    LiDARScanInspectorSheet(
                        scan: opened.scan,
                        sessionCache: model.scanSessionCache,
                        initialMode: .pointCloud3D,
                        existingLASURL: opened.url
                    )
                }
            }
            .alert("Kunde inte öppna LAS-fil", isPresented: Binding(
                get: { loadErrorMessage != nil },
                set: { if !$0 { loadErrorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(loadErrorMessage ?? "")
            }
            .alert("Felsökning vid import i Artportalen", isPresented: $showTroubleshooting) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("1. Kontrollera ditt koordinatsystem i Artportalen → Mina sidor → Min profil (Geographic WGS 84, SWEREF 99 TM eller RT90) och välj exakt samma i RST.\n2. Välj ”Projekt: Skyddsvärda träd” under inklistringsrutan på ImportSighting.\n3. Behåll rubrikraden inkluderad första gången du klistrar in.")
            }
            .confirmationDialog("Rensa alla sparade trädutkast?", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("Rensa allt", role: .destructive) {
                    Task { await model.clearAllDrafts() }
                }
                Button("Avbryt", role: .cancel) {}
            }
        }
    }

    @ViewBuilder
    private var diagnosticSection: some View {
        Section("Diagnostik (tillfällig för fälttest)") {
            Toggle("Behåll senaste \(DiagnosticLiDARArchive.maxRetainedScans) LiDAR-skanningar (LAS)", isOn: $model.diagnosticKeepLiDAR)
            Text("Sparar automatiskt LAS + metadata lokalt (även efter omstart). Tryck på en skanning nedan för att öppna den direkt i 3D-vyn (RGB / Klass).")
                .font(.caption2)
                .foregroundStyle(.secondary)

            if diagEntries.isEmpty {
                LabeledContent("Sparade diagnostik-LAS", value: "0 st")
                    .font(.caption)
            } else {
                ForEach(diagEntries) { entry in
                    diagnosticRow(entry)
                }

                ShareLink(items: diagEntries.map(\.lasURL)) {
                    Label("Dela alla diagnostik-LAS (\(diagEntries.count))", systemImage: "square.and.arrow.up")
                }
                Button(role: .destructive) {
                    DiagnosticLiDARArchive.clearAll()
                    diagEntries = []
                } label: {
                    Label("Rensa alla diagnostik-LAS", systemImage: "trash")
                }
            }
        }
    }

    private func diagnosticRow(_ entry: DiagnosticLiDARArchive.ArchivedScanSummary) -> some View {
        let isSaved = entry.tag == "sparad"
        let badgeColor: Color = isSaved ? .green : .orange
        return Button {
            openDiagnosticScan(entry)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(Self.diagTimeFormatter.string(from: entry.capturedAt))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                        Text(entry.tag)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(badgeColor.opacity(0.16), in: Capsule())
                            .foregroundStyle(badgeColor)
                    }
                    Text(diagSubtitle(for: entry))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let tele = diagTelemetryLine(for: entry) {
                        Text(tele)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.teal)
                    }
                }
                Spacer()
                if loadingEntryID == entry.id {
                    ProgressView()
                } else {
                    Image(systemName: "cube.transparent")
                        .font(.body)
                        .foregroundStyle(.green)
                }
            }
        }
        .disabled(loadingEntryID != nil)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                DiagnosticLiDARArchive.deleteEntry(entry)
                diagEntries = DiagnosticLiDARArchive.listEntries()
            } label: {
                Label("Ta bort", systemImage: "trash")
            }
        }
    }

    private static var appBuildLabel: String {
        let short = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "?"
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "?"
        return "\(short) (build \(build))"
    }

    private static let diagTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    private func diagSubtitle(for entry: DiagnosticLiDARArchive.ArchivedScanSummary) -> String {
        if let m = entry.metadata {
            if let d = m.diameterCm, let c = m.circumferenceCm {
                return "Ø \(Int(d.rounded())) cm · omkrets \(Int(c.rounded())) cm · \(Int(m.angularCoverageDegrees.rounded()))° · \(m.pointCount) pkt · \(entry.formattedSize)"
            }
            return "Ingen stam · \(m.pointCount) pkt · \(entry.formattedSize)"
        }
        return "\(entry.fileName) · \(entry.formattedSize)"
    }

    private func diagTelemetryLine(for entry: DiagnosticLiDARArchive.ArchivedScanSummary) -> String? {
        guard let m = entry.metadata else { return nil }
        var parts: [String] = []
        if let az = m.cameraAzimuthDegrees {
            parts.append("Az \(Int(az.rounded()))°")
        }
        if let dist = m.cameraDistanceToTrunkMeters {
            parts.append(String(format: "%.1f m", dist))
        }
        if let rgbD = m.rgbSilhouetteDiameterCm, let rgbC = m.rgbSilhouetteConfidence {
            parts.append("RGB Ø \(Int(rgbD.rounded())) cm (\(Int((rgbC * 100).rounded()))%)")
        }
        if let acc = m.gpsAccuracyMeters {
            parts.append("GPS ±\(Int(acc.rounded())) m")
        } else if m.latitude != nil {
            parts.append("GPS OK")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func openDiagnosticScan(_ entry: DiagnosticLiDARArchive.ArchivedScanSummary) {
        loadingEntryID = entry.id
        Task {
            do {
                let scan = try await DiagnosticLiDARArchive.loadScanForViewer(entry: entry)
                await MainActor.run {
                    loadingEntryID = nil
                    openedArchivedScan = (scan, entry.lasURL)
                }
            } catch {
                await MainActor.run {
                    loadingEntryID = nil
                    loadErrorMessage = error.localizedDescription
                }
            }
        }
    }
}
