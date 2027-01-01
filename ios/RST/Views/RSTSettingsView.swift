import SwiftUI

struct RSTSettingsView: View {
    @ObservedObject var model: RSTViewModel
    @State private var showTroubleshooting = false
    @State private var showClearConfirm = false
    @State private var backupURL: URL?
    @State private var diagLASFiles: [URL] = []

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

                Section("Diagnostik (tillfällig för fälttest)") {
                    Toggle("Behåll senaste \(DiagnosticLiDARArchive.maxRetainedScans) LiDAR-skanningar (LAS)", isOn: $model.diagnosticKeepLiDAR)
                    Text("Sparar automatiskt LAS + metadata lokalt (även efter omstart) för felsökning i fält. Stäng av innan publik release.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    LabeledContent("Sparade diagnostik-LAS", value: "\(diagLASFiles.count) st")
                        .font(.caption)

                    if !diagLASFiles.isEmpty {
                        ShareLink(items: diagLASFiles) {
                            Label("Dela sparade diagnostik-LAS (\(diagLASFiles.count))", systemImage: "square.and.arrow.up")
                        }
                        Button(role: .destructive) {
                            DiagnosticLiDARArchive.clearAll()
                            diagLASFiles = []
                        } label: {
                            Label("Rensa diagnostik-LAS", systemImage: "trash")
                        }
                    }
                }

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
                diagLASFiles = DiagnosticLiDARArchive.listLASFiles()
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

    private static var appBuildLabel: String {
        let short = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "?"
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "?"
        return "\(short) (build \(build))"
    }
}
