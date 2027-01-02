import SwiftUI
import UIKit

struct DraftsExportView: View {
    @ObservedObject var model: RSTViewModel
    @State private var showPasteSheet = false
    @State private var shareFileURL: URL?
    @State private var showShareSheet = false
    @State private var exportError: String?

    var body: some View {
        NavigationStack {
            Group {
                if model.drafts.isEmpty {
                    ContentUnavailableView(
                        "Inga trädutkast ännu",
                        systemImage: "tree",
                        description: Text("Gå till fliken Fält, lås GPS-position, fyll i eller diktera trädet och tryck Spara utkast.")
                    )
                } else {
                    List {
                        ForEach(model.drafts) { draft in
                            Button {
                                model.editDraft(draft)
                            } label: {
                                HStack(alignment: .center, spacing: 10) {
                                    if let firstPhoto = draft.photoFilenames.first,
                                       let thumb = TreePhotoStore.loadThumbnail(filename: firstPhoto, draftID: draft.id, maxPixelSize: 120) {
                                        Image(uiImage: thumb)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 52, height: 52)
                                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    }

                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack {
                                            Text(draft.species)
                                                .font(.headline)
                                            if let circ = draft.stemCircumferenceCm {
                                                let diam = Int((Double(circ) / .pi).rounded())
                                                Text("· \(circ) cm (Ø \(diam))")
                                                    .font(.subheadline)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Text(draft.observationDate)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }

                                        HStack(spacing: 8) {
                                            Label(draft.localName, systemImage: "mappin")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                            if !draft.photoFilenames.isEmpty {
                                                Label("\(draft.photoFilenames.count)", systemImage: "camera.fill")
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(.blue)
                                            }
                                            Spacer()
                                            let sst = draft.sstEvaluation
                                            Text(sst.passes ? (sst.criterion ?? "SST OK") : "Ej SST")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background((sst.passes ? Color.green : Color.orange).opacity(0.16), in: Capsule())
                                                .foregroundStyle(sst.passes ? .green : .orange)
                                        }

                                        Text("\(draft.treeStatus) · \(draft.hollowStage) · \(draft.managementNeed)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    Task { await model.deleteDraft(id: draft.id) }
                                } label: {
                                    Label("Ta bort", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Utkast (\(model.drafts.count))")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showPasteSheet = true
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .disabled(model.drafts.isEmpty)
                    .accessibilityLabel("Kopiera & klistra in i Artportalen")

                    Menu {
                        Button {
                            showPasteSheet = true
                        } label: {
                            Label("Kopiera & klistra in (TSV)", systemImage: "doc.on.clipboard")
                        }
                        Button {
                            do {
                                shareFileURL = try model.buildXLSXFile(for: model.drafts)
                                showShareSheet = true
                            } catch {
                                exportError = error.localizedDescription
                            }
                        } label: {
                            Label("Exportera / Dela XLSX", systemImage: "tablecells")
                        }
                        Button {
                            do {
                                shareFileURL = try model.buildGeoJSONFile(for: model.drafts)
                                showShareSheet = true
                            } catch {
                                exportError = error.localizedDescription
                            }
                        } label: {
                            Label("Exportera / Dela GeoJSON", systemImage: "map")
                        }

                        let allPhotoURLs = model.allSavedDraftPhotoURLs()
                        if !allPhotoURLs.isEmpty {
                            ShareLink(items: allPhotoURLs) {
                                Label("Dela alla trädfoton (\(allPhotoURLs.count))", systemImage: "photo.on.rectangle.angled")
                            }
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(model.drafts.isEmpty)
                }
            }
            .sheet(isPresented: $showPasteSheet) {
                RSTPasteExportSheet(model: model, drafts: model.drafts)
            }
            .sheet(isPresented: $showShareSheet) {
                if let url = shareFileURL {
                    NavigationStack {
                        VStack(spacing: 18) {
                            Image(systemName: "doc.richtext.fill")
                                .font(.system(size: 52))
                                .foregroundStyle(Color.accentColor)
                            Text(url.lastPathComponent)
                                .font(.headline)
                                .multilineTextAlignment(.center)
                            Text("Koordinatsystem: \(model.coordinateSystem.rawValue)\nKom ihåg att välja ”Projekt: Skyddsvärda träd” vid import i Artportalen.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            ShareLink(item: url) {
                                Label("Dela / Spara fil", systemImage: "square.and.arrow.up")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.borderedProminent)
                            Spacer()
                        }
                        .padding(24)
                        .navigationTitle("Export")
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Stäng") { showShareSheet = false }
                            }
                        }
                    }
                    .presentationDetents([.medium])
                }
            }
            .alert("Exportfel", isPresented: .constant(exportError != nil)) {
                Button("OK") { exportError = nil }
            } message: {
                Text(exportError ?? "")
            }
        }
    }
}

private struct RSTPasteExportSheet: View {
    @ObservedObject var model: RSTViewModel
    let drafts: [TreeDraft]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var includeHeaders = true
    @State private var copiedFeedback = false
    @State private var showTroubleshooting = false

    private var tsvText: String {
        model.buildTSV(for: drafts, includeHeaders: includeHeaders)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                VStack(spacing: 4) {
                    Text("Kopiera & klistra in i Artportalen (\(drafts.count))")
                        .font(.title3.weight(.semibold))
                    Text("Välj ”Projekt: Skyddsvärda träd” under inklistringsrutan på artportalen.se/ImportSighting.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Picker("Koordinatsystem", selection: $model.coordinateSystem) {
                            ForEach(TreeCoordinateSystem.allCases) { crs in
                                Text(crs.rawValue).tag(crs)
                            }
                        }
                        .pickerStyle(.segmented)

                        Button {
                            showTroubleshooting = true
                        } label: {
                            Image(systemName: "info.circle")
                                .font(.title3)
                        }
                        .accessibilityLabel("Felsökning koordinatsystem")
                    }

                    Text("Koordinatsystemet måste stämma med Artportalen → Mina sidor → Min profil (standard: WGS84 med decimalkomma).")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Toggle("Inkludera rubrikrad (50 kolumner)", isOn: $includeHeaders)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                }

                ScrollView([.horizontal, .vertical]) {
                    Text(tsvText)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .frame(maxHeight: 190)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))

                VStack(spacing: 10) {
                    Button {
                        copyTSV()
                        if let url = URL(string: "https://www.artportalen.se/ImportSighting") {
                            openURL(url)
                        }
                    } label: {
                        Label("Kopiera & öppna Artportalen", systemImage: "safari")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)

                    HStack(spacing: 10) {
                        Button {
                            copyTSV()
                        } label: {
                            Label(
                                copiedFeedback ? "Kopierat!" : "Kopiera tabell",
                                systemImage: copiedFeedback ? "checkmark.circle.fill" : "doc.on.clipboard"
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.bordered)
                        .tint(copiedFeedback ? .green : .accentColor)

                        ShareLink(item: tsvText) {
                            Label("Dela", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.bordered)
                    }
                }

                Text("Obs: kopiering publicerar inte i Artportalen. Kontrollera alltid rader innan publicering.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Spacer(minLength: 0)
            }
            .padding(20)
            .navigationTitle("Klistra in (TSV)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Stäng") { dismiss() }
                }
            }
            .alert("Utropstecken vid import i Artportalen?", isPresented: $showTroubleshooting) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Om Artportalen visar ”Ogiltigt värde: ej ett decimaltal” eller ”Fältet är obligatoriskt”:\n\n1. Öppna Artportalen → Mina sidor → Min profil → Koordinatsystem.\n2. Kontrollera om du har valt Geographic (WGS 84), SWEREF 99 TM eller RT90.\n3. Välj exakt samma system här i RST (standard: WGS84 med svenskt decimalkomma).\n4. Kom ihåg att välja ”Projekt: Skyddsvärda träd” i rullgardinsmenyn under inklistringsrutan.")
            }
        }
    }

    private func copyTSV() {
        UIPasteboard.general.string = tsvText
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        copiedFeedback = true
    }
}
