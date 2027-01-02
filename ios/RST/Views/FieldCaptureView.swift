import CoreLocation
import MapKit
import SwiftUI

struct FieldCaptureView: View {
    @ObservedObject var model: RSTViewModel
    @ObservedObject var locationManager: RSTLocationManager
    @ObservedObject var voiceHelper: TreeVoiceHelper

    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var useSatelliteMap = false
    @State private var selectedExistingTree: ExistingTreeRecord?
    @State private var showTaxonPicker = false
    @State private var showExtraAttributes = false
    @State private var showLiDARScanner = false
    @State private var showLastScan2D = false
    @State private var showLastScan3D = false
    @State private var circumferenceInput = ""
    @State private var diameterInput = ""
    @FocusState private var focusedSizeField: SizeField?

    private enum SizeField {
        case circumference
        case diameter
    }

    private var lockedCoordinate: CLLocationCoordinate2D? {
        guard let lat = model.currentDraft.latitude, let lon = model.currentDraft.longitude else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    mapSection
                    positionControls
                    voiceQuickFillCard
                    if let warning = model.duplicateWarning {
                        banner(text: warning, icon: "exclamationmark.triangle.fill", color: .orange)
                    }
                    if let snap = model.snapMessage {
                        banner(text: snap, icon: "scope", color: .blue)
                    }
                    if let err = model.validationBanner {
                        banner(text: err, icon: "xmark.octagon.fill", color: .red)
                    }
                    if let toast = model.saveSuccessToast {
                        banner(text: toast, icon: "checkmark.circle.fill", color: .green)
                    }
                    coreFieldsCard
                    TreePhotosCard(model: model)
                    sstBannerCard
                    extraAttributesCard
                    saveButtonsRow
                    PerunFooter()
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 28)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Skyddsvärda Träd")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if model.isEditingExistingDraft {
                        Button("Nytt träd") { model.startNewDraft() }
                    }
                }
            }
            .sheet(item: $selectedExistingTree) { tree in
                ExistingTreeDetailSheet(tree: tree) {
                    Task {
                        await model.setLockedTreePoint(latitude: tree.latitude, longitude: tree.longitude, accuracyMeters: tree.accuracyMeters ?? 5)
                        if !tree.localName.isEmpty {
                            model.currentDraft.localName = tree.localName
                        }
                    }
                    selectedExistingTree = nil
                }
            }
            .sheet(isPresented: $showTaxonPicker) {
                TaxonPickerSheet(taxa: model.taxa, currentSpecies: model.currentDraft.species) { chosen in
                    model.currentDraft.species = chosen.artnamn
                    model.currentDraft.scientificName = chosen.scientificName
                }
            }
            .fullScreenCover(isPresented: $showLiDARScanner) {
                LiDARScannerView(
                    sessionCache: model.scanSessionCache,
                    locationManager: model.locationManager,
                    minFilterEnabled: $model.lidarMinFilterEnabled,
                    minFilterDiameterCm: $model.lidarMinFilterDiameterCm,
                    onCommitCircumference: { scan in
                        model.applyLiDARScan(scan)
                        showLiDARScanner = false
                    },
                    onCancel: {
                        showLiDARScanner = false
                    }
                )
            }
            .sheet(isPresented: $showLastScan2D) {
                if let scan = model.lastCompletedLiDARScan {
                    LiDARScanInspectorSheet(scan: scan, sessionCache: model.scanSessionCache, initialMode: .slice2D)
                }
            }
            .sheet(isPresented: $showLastScan3D) {
                if let scan = model.lastCompletedLiDARScan {
                    LiDARScanInspectorSheet(scan: scan, sessionCache: model.scanSessionCache, initialMode: .pointCloud3D)
                }
            }
            .onAppear {
                cameraPosition = .region(model.mapRegion)
                syncSizeFieldsFromModel()
            }
            .onChange(of: model.currentDraft.stemCircumferenceCm) { _, _ in
                if focusedSizeField == nil {
                    syncSizeFieldsFromModel()
                }
            }
            .onChange(of: model.lastCompletedLiDARScan?.id) { _, _ in
                focusedSizeField = nil
                syncSizeFieldsFromModel()
            }
            .onChange(of: model.currentDraft.id) { _, _ in
                focusedSizeField = nil
                syncSizeFieldsFromModel()
            }
            .onChange(of: model.currentDraft.latitude) { _, _ in
                if let coord = lockedCoordinate {
                    cameraPosition = .region(MKCoordinateRegion(center: coord, span: MKCoordinateSpan(latitudeDelta: 0.004, longitudeDelta: 0.004)))
                }
            }
        }
    }

    // MARK: - Map Section

    private var mapSection: some View {
        ZStack(alignment: .topTrailing) {
            MapReader { proxy in
                Map(position: $cameraPosition) {
                    UserAnnotation()

                    ForEach(model.existingTrees) { tree in
                        Annotation(tree.species, coordinate: tree.coordinate) {
                            Button {
                                selectedExistingTree = tree
                            } label: {
                                Circle()
                                    .fill(tree.layerId == 1 ? Color.orange : Color(red: 0.13, green: 0.55, blue: 0.28))
                                    .frame(width: 16, height: 16)
                                    .overlay(Circle().stroke(.white, lineWidth: 1.5))
                                    .shadow(radius: 1.5)
                            }
                        }
                    }

                    if let coord = lockedCoordinate {
                        if let acc = model.currentDraft.coordinateAccuracyMeters, acc > 0 {
                            MapCircle(center: coord, radius: acc)
                                .foregroundStyle(Color.red.opacity(0.14))
                                .stroke(Color.red.opacity(0.6), lineWidth: 1.2)
                        }
                        Annotation("Trädpunkt", coordinate: coord) {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: "tree.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(.red)
                                    .background(Circle().fill(.white))
                                if !model.currentDraft.photoFilenames.isEmpty {
                                    Text("\(model.currentDraft.photoFilenames.count)")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Color.blue, in: Capsule())
                                        .offset(x: 6, y: -4)
                                }
                            }
                        }
                    }
                }
                .mapStyle(useSatelliteMap ? .hybrid : .standard(elevation: .realistic))
                .onMapCameraChange(frequency: .onEnd) { ctx in
                    model.mapRegion = ctx.region
                }
                .onTapGesture { screenPoint in
                    if let coord = proxy.convert(screenPoint, from: .local) {
                        Task {
                            await model.setLockedTreePoint(latitude: coord.latitude, longitude: coord.longitude)
                        }
                    }
                }
            }
            .frame(height: 260)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            VStack(spacing: 8) {
                Button {
                    useSatelliteMap.toggle()
                } label: {
                    Image(systemName: useSatelliteMap ? "map.fill" : "globe.europe.africa.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(8)
                        .background(.ultraThinMaterial, in: Circle())
                }

                if let loc = locationManager.currentLocation {
                    Button {
                        cameraPosition = .region(MKCoordinateRegion(
                            center: loc.coordinate,
                            span: MKCoordinateSpan(latitudeDelta: 0.004, longitudeDelta: 0.004)
                        ))
                    } label: {
                        Image(systemName: "location.fill")
                            .font(.subheadline.weight(.semibold))
                            .padding(8)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                }
            }
            .padding(10)
        }
    }

    private var positionControls: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    locationManager.toggleTracking()
                } label: {
                    Label(
                        locationManager.isTracking ? "Stoppa GPS" : "GPS på",
                        systemImage: locationManager.isTracking ? "location.slash.fill" : "location.fill"
                    )
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(locationManager.isTracking ? .orange : .accentColor)

                Button {
                    Task { await model.lockCurrentGPSAsTreePoint() }
                } label: {
                    Label("Lås GPS som träd", systemImage: "pin.fill")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }

            HStack(spacing: 8) {
                Button {
                    Task { await model.loadExistingTreesForCurrentRegion() }
                } label: {
                    if model.isLoadingTrees {
                        ProgressView().controlSize(.small)
                            .frame(maxWidth: .infinity)
                    } else {
                        Label("Ladda SLU-trädposter", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(model.isLoadingTrees)

                if let loc = locationManager.currentLocation {
                    Text("GPS ±\(Int(max(1, loc.horizontalAccuracy.rounded()))) m")
                        .font(.caption2.monospaced())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                }
            }

            if let msg = model.treeStatusMessage {
                Text(msg)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("Tips: tryck på kartan eller ”Lås GPS som träd” för att sätta trädpunkt. Gröna prickar = Artportalen, orange = f.d. Trädportalen.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Voice Quick-Fill & Guided Hands-Free Tree Interview

    private var voiceQuickFillCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    model.isGuidedVoicePresented = true
                } label: {
                    Label("Röstguide (dialog)", systemImage: "waveform.and.mic")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.13, green: 0.42, blue: 0.27))

                Button {
                    model.toggleVoiceFill()
                } label: {
                    Label(
                        voiceHelper.isListening ? "Stopp" : "Snabbdiktat",
                        systemImage: voiceHelper.isListening ? "stop.circle.fill" : "mic.fill"
                    )
                    .font(.subheadline.weight(.semibold))
                    .padding(.vertical, 5)
                }
                .buttonStyle(.bordered)
                .tint(voiceHelper.isListening ? .red : .accentColor)
            }

            if !voiceHelper.liveTranscript.isEmpty {
                Text("”\(voiceHelper.liveTranscript)”")
                    .font(.caption)
                    .foregroundStyle(.primary)
            } else {
                Text("Röstguide ställer obligatoriska frågor i följd. Säg ”Hoppa över”, ”Nästa träd” eller ”Avsluta”.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let err = voiceHelper.errorText {
                Text(err).font(.caption2).foregroundStyle(.red)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Grunduppgifter (Required Core Fields)

    private var coreFieldsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Grunduppgifter")
                .font(.headline)

            // Species autocomplete button + editable field
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Artnamn *").font(.caption.weight(.semibold))
                    Spacer()
                    if !model.currentDraft.scientificName.isEmpty {
                        Text(model.currentDraft.scientificName)
                            .font(.caption).italic().foregroundStyle(.secondary)
                    }
                }
                Button {
                    showTaxonPicker = true
                } label: {
                    HStack {
                        Text(model.currentDraft.species.isEmpty ? "Välj trädslag från TaxonList…" : model.currentDraft.species)
                            .foregroundStyle(model.currentDraft.species.isEmpty ? .secondary : .primary)
                        Spacer()
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }

            // Lokalnamn + 1-tap candidate chips (SLU trees + SOS WFS + SCB kommun!)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Lokalnamn i Artportalen *").font(.caption.weight(.semibold))
                    Spacer()
                    if model.isLoadingLocalities {
                        ProgressView().controlSize(.mini)
                    } else if let lat = model.currentDraft.latitude, let lon = model.currentDraft.longitude {
                        Button("Uppdatera lokaler") {
                            Task { await model.refreshLocalityCandidates(latitude: lat, longitude: lon) }
                        }
                        .font(.caption2)
                    }
                }

                TextField("t.ex. Breared eller Simlångsdalen", text: $model.currentDraft.localName)
                    .textFieldStyle(.roundedBorder)

                if !model.localityCandidates.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(model.localityCandidates) { cand in
                                Button {
                                    model.currentDraft.localName = cand.name
                                } label: {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(cand.name)
                                            .font(.caption.weight(.medium))
                                            .lineLimit(1)
                                        Text(candidateSubtitle(cand))
                                            .font(.system(size: 9))
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        model.currentDraft.localName == cand.name
                                            ? Color.accentColor.opacity(0.18)
                                            : Color(.systemBackground),
                                        in: RoundedRectangle(cornerRadius: 10)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10)
                                            .stroke(model.currentDraft.localName == cand.name ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            // Coordinates & Accuracy summary
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Position (\(model.coordinateSystem.rawValue))").font(.caption2).foregroundStyle(.secondary)
                    Text(formattedCoordinateSummary)
                        .font(.caption.monospaced())
                        .foregroundStyle(lockedCoordinate == nil ? .red : .primary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Noggrannhet (m) *").font(.caption2).foregroundStyle(.secondary)
                    TextField("50", value: $model.currentDraft.coordinateAccuracyMeters, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 76)
                }
            }

            // Stem Circumference & Stem Diameter (2-way auto-calculated + on-device LiDAR button!)
            let isTreeMissing = (model.currentDraft.treeStatus == "Träd saknas")
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .bottom, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(isTreeMissing ? "Stamomkrets (cm)" : "Stamomkrets (cm) *")
                            .font(.caption.weight(.semibold))
                        TextField("t.ex. 340", text: $circumferenceInput)
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .disabled(isTreeMissing)
                            .focused($focusedSizeField, equals: .circumference)
                            .onChange(of: circumferenceInput) { _, newValue in
                                guard focusedSizeField == .circumference else { return }
                                handleCircumferenceEdited(newValue)
                            }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Stamdiameter (cm)")
                            .font(.caption.weight(.semibold))
                        TextField("t.ex. 108", text: $diameterInput)
                            .keyboardType(.decimalPad)
                            .textFieldStyle(.roundedBorder)
                            .disabled(isTreeMissing)
                            .focused($focusedSizeField, equals: .diameter)
                            .onChange(of: diameterInput) { _, newValue in
                                guard focusedSizeField == .diameter else { return }
                                handleDiameterEdited(newValue)
                            }
                    }

                    Button {
                        focusedSizeField = nil
                        showLiDARScanner = true
                    } label: {
                        Label("LiDAR", systemImage: "viewfinder")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.13, green: 0.42, blue: 0.27))
                    .disabled(isTreeMissing)
                    .accessibilityLabel("Mät stamomkrets och diameter med LiDAR")
                }

                Text("Ange måttbandets omkrets eller klavens diameter – det andra fältet räknas om automatiskt (omkrets = π × diameter).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                // Optional on-demand review strip for the last completed LiDAR scan
                if let lastScan = model.lastCompletedLiDARScan, let circ = lastScan.fit.roundedCircumferenceCm {
                    let diamText = lastScan.fit.diameterCm.map { String(format: " (Ø %.1f cm)", $0).replacingOccurrences(of: ".", with: ",") } ?? ""
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "viewfinder.circle.fill")
                                .foregroundStyle(Color.accentColor)
                            Text("Senaste LiDAR: \(circ) cm\(diamText)" + (lastScan.fit.uncertaintyCm.map { " ±\(Int($0.rounded())) cm" } ?? "") + " · \(lastScan.fit.quality.rawValue)")
                                .font(.caption2.weight(.semibold))
                            Spacer()
                            Button("2D Snitt") { showLastScan2D = true }
                                .font(.caption2.weight(.semibold))
                            Button("3D") { showLastScan3D = true }
                                .font(.caption2.weight(.semibold))
                        }
                        if let sstWarn = lastScan.fit.sstThresholdWarning {
                            Text(sstWarn)
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                        if let irreg = lastScan.fit.irregularityNote {
                            Text(irreg)
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(8)
                    .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                }

                // Vitality on its own dedicated line
                VStack(alignment: .leading, spacing: 4) {
                    Text(isTreeMissing || model.currentDraft.treeStatus != "Levande" ? "Vitalitet (valfri)" : "Vitalitet (%) *")
                        .font(.caption.weight(.semibold))
                    TextField("0–100", value: $model.currentDraft.vitalityPercent, format: .number)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                        .disabled(isTreeMissing)
                }
            }

            // Core Pickers from form-values.json
            pickerRow(title: "Trädstatus *", selection: $model.currentDraft.treeStatus, options: model.formValues.treeStatus.map(\.value))
            if isTreeMissing {
                Text("Träd saknas – stamomkrets, vitalitet, hålstadium och åtgärdsbehov behöver inte anges.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            pickerRow(title: isTreeMissing ? "Hålstadium (valfri)" : "Hålstadium *", selection: $model.currentDraft.hollowStage, options: model.formValues.hollowStage.map(\.value))
            pickerRow(title: isTreeMissing ? "Åtgärdsbehov (valfri)" : "Åtgärdsbehov *", selection: $model.currentDraft.managementNeed, options: model.formValues.managementNeed.map(\.value))

            VStack(alignment: .leading, spacing: 4) {
                Text("Observationsdatum *").font(.caption.weight(.semibold))
                TextField("yyyy-MM-dd", text: $model.currentDraft.observationDate)
                    .textFieldStyle(.roundedBorder)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Live SST Validation Banner

    private var sstBannerCard: some View {
        let eval = model.currentDraft.sstEvaluation
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: eval.passes ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                .foregroundStyle(eval.passes ? .green : .orange)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(eval.passes ? "SST-kriterium uppfyllt (\(eval.criterion ?? ""))" : "SST-kontroll")
                    .font(.caption.weight(.semibold))
                Text(eval.message)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .background((eval.passes ? Color.green : Color.orange).opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Collapsible Ytterligare attribut (All Remaining Project Parameters)

    private var extraAttributesCard: some View {
        DisclosureGroup("Ytterligare attribut (projektparametrar)", isExpanded: $showExtraAttributes) {
            VStack(alignment: .leading, spacing: 10) {
                optionalPicker(title: "Specificering av hål", selection: $model.currentDraft.holeSpecification, options: model.formValues.holeSpecification.map(\.value))
                optionalPicker(title: "Mulmvolym", selection: $model.currentDraft.mulmVolume, options: model.formValues.mulmVolume.map(\.value))
                optionalPicker(title: "Karaktärsdrag 1", selection: $model.currentDraft.characteristic1, options: model.formValues.characteristics.map(\.value))
                optionalPicker(title: "Karaktärsdrag 2", selection: $model.currentDraft.characteristic2, options: model.formValues.characteristics.map(\.value))
                optionalPicker(title: "Karaktärsdrag 3", selection: $model.currentDraft.characteristic3, options: model.formValues.characteristics.map(\.value))

                VStack(alignment: .leading, spacing: 4) {
                    Text("Grendiameter på hamlingsträd (cm)").font(.caption.weight(.semibold))
                    TextField("Valfritt", value: $model.currentDraft.pollardBranchDiameterCm, format: .number)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                }

                Divider()
                Text("Vedartad vegetation under kronan").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                optionalPicker(title: "Buskar under kronan", selection: $model.currentDraft.woodyShrubsUnderCrown, options: model.formValues.vegetationCoverage.map(\.value))
                optionalPicker(title: "Sly & ungträd under kronan", selection: $model.currentDraft.woodyYoungTreesUnderCrown, options: model.formValues.vegetationCoverage.map(\.value))
                optionalPicker(title: "Lövträd & tall under kronan", selection: $model.currentDraft.woodyBroadleafPineUnderCrown, options: model.formValues.vegetationCoverage.map(\.value))
                optionalPicker(title: "Gran under kronan", selection: $model.currentDraft.woodySpruceUnderCrown, options: model.formValues.vegetationCoverage.map(\.value))

                Text("Vedartad vegetation utanför kronan").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                optionalPicker(title: "Buskar utanför kronan", selection: $model.currentDraft.woodyShrubsOutsideCrown, options: model.formValues.vegetationCoverage.map(\.value))
                optionalPicker(title: "Sly & ungträd utanför kronan", selection: $model.currentDraft.woodyYoungTreesOutsideCrown, options: model.formValues.vegetationCoverage.map(\.value))
                optionalPicker(title: "Lövträd & tall utanför kronan", selection: $model.currentDraft.woodyBroadleafPineOutsideCrown, options: model.formValues.vegetationCoverage.map(\.value))
                optionalPicker(title: "Gran utanför kronan", selection: $model.currentDraft.woodySpruceOutsideCrown, options: model.formValues.vegetationCoverage.map(\.value))

                Divider()
                optionalPicker(title: "Omgivning 1", selection: $model.currentDraft.surrounding1, options: model.formValues.surrounding.map(\.value))
                optionalPicker(title: "Omgivning 2", selection: $model.currentDraft.surrounding2, options: model.formValues.surrounding.map(\.value))
                optionalPicker(title: "Omgivning 3", selection: $model.currentDraft.surrounding3, options: model.formValues.surrounding.map(\.value))
                optionalPicker(title: "Pågående markanvändning", selection: $model.currentDraft.landUse, options: model.formValues.landUse.map(\.value))

                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("Publik kommentar").font(.caption.weight(.semibold))
                    TextField("Valfri kommentar…", text: $model.currentDraft.publicComment, axis: .vertical)
                        .lineLimit(2...4)
                        .textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Privat kommentar").font(.caption.weight(.semibold))
                    TextField("Egna anteckningar…", text: $model.currentDraft.privateComment, axis: .vertical)
                        .lineLimit(2...3)
                        .textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Med-observatör").font(.caption.weight(.semibold))
                    TextField("Namn eller rapportörs-ID", text: $model.currentDraft.coObserver)
                        .textFieldStyle(.roundedBorder)
                }
            }
            .padding(.top, 10)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var saveButtonsRow: some View {
        HStack(spacing: 10) {
            Button {
                Task {
                    if await model.saveCurrentDraft() {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    } else {
                        UINotificationFeedbackGenerator().notificationOccurred(.warning)
                    }
                }
            } label: {
                Label(
                    model.isEditingExistingDraft ? "Uppdatera utkast" : "Spara utkast",
                    systemImage: "checkmark.circle.fill"
                )
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    // MARK: - Helpers

    private func syncSizeFieldsFromModel() {
        if let circ = model.currentDraft.stemCircumferenceCm, circ > 0 {
            circumferenceInput = "\(circ)"
            // If this exact circumference came from the latest LiDAR scan, show its exact Ø to 1 decimal;
            // otherwise compute Ø = omkrets / π cleanly.
            if let scan = model.lastCompletedLiDARScan,
               scan.fit.roundedCircumferenceCm == circ,
               let exactDiam = scan.fit.diameterCm {
                diameterInput = Self.formatDiameter(exactDiam)
            } else {
                diameterInput = Self.formatDiameter(Double(circ) / .pi)
            }
        } else {
            circumferenceInput = ""
            diameterInput = ""
        }
    }

    private func handleCircumferenceEdited(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            model.currentDraft.stemCircumferenceCm = nil
            diameterInput = ""
            return
        }
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        if let val = Double(normalized), val > 0 {
            let cm = Int(val.rounded())
            model.currentDraft.stemCircumferenceCm = cm
            diameterInput = Self.formatDiameter(Double(cm) / .pi)
        }
    }

    private func handleDiameterEdited(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            model.currentDraft.stemCircumferenceCm = nil
            circumferenceInput = ""
            return
        }
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        if let diam = Double(normalized), diam > 0 {
            let cm = Int((diam * .pi).rounded())
            model.currentDraft.stemCircumferenceCm = cm
            circumferenceInput = "\(cm)"
        }
    }

    private static func formatDiameter(_ cm: Double) -> String {
        String(format: "%.1f", cm).replacingOccurrences(of: ".", with: ",")
    }

    private var formattedCoordinateSummary: String {
        guard let lat = model.currentDraft.latitude, let lon = model.currentDraft.longitude else {
            return "Ej satt — lås GPS eller tryck karta"
        }
        switch model.coordinateSystem {
        case .wgs84:
            return String(format: "O %.6f, N %.6f", lon, lat).replacingOccurrences(of: ".", with: ",")
        case .sweref99TM:
            let sw = SwedishGrid.toSWEREF99TM(latitude: lat, longitude: lon)
            return "O \(sw.roundedEasting), N \(sw.roundedNorthing)"
        case .rt90:
            let rt = SwedishGrid.toRT90(latitude: lat, longitude: lon)
            return "O \(rt.roundedEasting), N \(rt.roundedNorthing)"
        }
    }

    private func candidateSubtitle(_ c: LocalityCandidate) -> String {
        var parts = [c.source.rawValue]
        if let d = c.distanceMeters { parts.append("\(Int(d.rounded())) m") }
        return parts.joined(separator: " · ")
    }

    private func pickerRow(title: String, selection: Binding<String>, options: [String]) -> some View {
        HStack {
            Text(title).font(.caption.weight(.semibold))
            Spacer()
            Picker(title, selection: selection) {
                ForEach(options, id: \.self) { opt in
                    Text(opt).tag(opt)
                }
            }
            .labelsHidden()
        }
    }

    private func optionalPicker(title: String, selection: Binding<String>, options: [String]) -> some View {
        HStack {
            Text(title).font(.caption)
            Spacer()
            Picker(title, selection: selection) {
                Text("—").tag("")
                ForEach(options, id: \.self) { opt in
                    Text(opt).tag(opt)
                }
            }
            .labelsHidden()
        }
    }

    private func banner(text: String, icon: String, color: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).font(.caption).foregroundStyle(.primary)
            Spacer()
        }
        .padding(10)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Existing Tree Detail Sheet

private struct ExistingTreeDetailSheet: View {
    let tree: ExistingTreeRecord
    let onUsePoint: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                LabeledContent("Art", value: tree.species)
                if !tree.observationDate.isEmpty { LabeledContent("Datum", value: tree.observationDate) }
                LabeledContent("Källa", value: tree.sourceProject)
                if !tree.localName.isEmpty { LabeledContent("Lokalnamn", value: tree.localName) }
                if !tree.circumferenceCm.isEmpty { LabeledContent("Stamomkrets", value: "\(tree.circumferenceCm) cm") }
                if !tree.treeStatus.isEmpty { LabeledContent("Trädstatus", value: tree.treeStatus) }
                if !tree.hollowStage.isEmpty { LabeledContent("Hålstadium", value: tree.hollowStage) }
                if !tree.managementNeed.isEmpty { LabeledContent("Åtgärdsbehov", value: tree.managementNeed) }
                if let acc = tree.accuracyMeters { LabeledContent("Noggrannhet", value: "\(Int(acc.rounded())) m") }
                if !tree.artportalenID.isEmpty { LabeledContent("ID", value: tree.artportalenID) }

                Section {
                    Button {
                        onUsePoint()
                    } label: {
                        Label("Använd denna punkt & lokalnamn", systemImage: "scope")
                            .font(.headline)
                    }
                }
            }
            .navigationTitle("Befintligt skyddsvärt träd")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Stäng") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Taxon Autocomplete Sheet (TaxonList.csv)

private struct TaxonPickerSheet: View {
    let taxa: [TreeTaxon]
    let currentSpecies: String
    let onSelect: (TreeTaxon) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var filtered: [TreeTaxon] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return taxa }
        return taxa.filter {
            $0.artnamn.lowercased().contains(q) || $0.scientificName.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List(filtered) { taxon in
                Button {
                    onSelect(taxon)
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(taxon.artnamn).font(.body.weight(.medium))
                                if !taxon.redlistCategory.isEmpty {
                                    Text(taxon.redlistCategory)
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.red.opacity(0.15), in: Capsule())
                                        .foregroundStyle(.red)
                                }
                            }
                            if !taxon.scientificName.isEmpty {
                                Text(taxon.scientificName).font(.caption).italic().foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if taxon.artnamn == currentSpecies {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            .searchable(text: $query, prompt: "Sök svenskt eller vetenskapligt namn…")
            .navigationTitle("Välj trädslag")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Avbryt") { dismiss() }
                }
            }
        }
    }
}
