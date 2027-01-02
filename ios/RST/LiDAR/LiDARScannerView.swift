import ARKit
import RSTLiDARCore
import SceneKit
import SwiftUI

struct LiDARScannerView: View {
    @StateObject private var controller = LiDARScannerController()
    let sessionCache: ScanSessionCache
    @ObservedObject var locationManager: RSTLocationManager
    @Binding var minFilterEnabled: Bool
    @Binding var minFilterDiameterCm: Double
    let onCommitCircumference: (CompletedLiDARScan) -> Void
    let onCancel: () -> Void

    @State private var reviewScan: CompletedLiDARScan?
    @State private var show2DReview = false
    @State private var show3DReview = false
    @State private var showFilterSheet = false

    var body: some View {
        ZStack {
            if !controller.isLiDARSupported {
                unsupportedDeviceView
            } else if controller.cameraPermissionDenied {
                cameraDeniedView
            } else {
                ARLiDARContainerView(controller: controller)
                    .ignoresSafeArea()

                // Subtle center aim reticle
                reticleOverlay

                // HUD controls
                VStack(spacing: 10) {
                    topBar
                    if let warning = controller.trackingWarning {
                        hudBanner(warning, icon: "exclamationmark.triangle.fill", color: .orange)
                    } else if let motion = controller.motionWarning {
                        hudBanner(motion, icon: "figure.walk.motion", color: .yellow)
                    }
                    Spacer()
                    liveMeasurementCard
                    bottomActionBar
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 16)
            }
        }
        .onAppear {
            controller.minFilterDiameterCm = minFilterEnabled ? minFilterDiameterCm : nil
            locationManager.startHeadingUpdates()
        }
        .onChange(of: minFilterEnabled) { _, enabled in
            controller.minFilterDiameterCm = enabled ? minFilterDiameterCm : nil
        }
        .onChange(of: minFilterDiameterCm) { _, val in
            if minFilterEnabled {
                controller.minFilterDiameterCm = val
            }
        }
        .onDisappear {
            locationManager.stopHeadingUpdates()
            controller.stopAndReleaseResources()
        }
        .sheet(isPresented: $showFilterSheet) {
            diameterFilterSheet
        }
        .sheet(isPresented: $show2DReview) {
            if let scan = reviewScan {
                LiDARScanInspectorSheet(scan: scan, sessionCache: sessionCache, initialMode: .slice2D)
            }
        }
        .sheet(isPresented: $show3DReview) {
            if let scan = reviewScan {
                LiDARScanInspectorSheet(scan: scan, sessionCache: sessionCache, initialMode: .pointCloud3D)
            }
        }
    }

    // MARK: - HUD Components

    private var reticleOverlay: some View {
        ZStack {
            Circle()
                .stroke(
                    controller.currentFit.guidance == .noSuitableTrunkCandidate
                        ? Color.orange.opacity(0.75)
                        : Color.white.opacity(0.75),
                    lineWidth: 1.5
                )
                .frame(width: 44, height: 44)
            Circle()
                .fill(
                    controller.currentFit.isValid
                        ? Color.green
                        : (controller.currentFit.guidance == .noSuitableTrunkCandidate ? Color.orange : Color.white)
                )
                .frame(width: 6, height: 6)
        }
        .allowsHitTesting(false)
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Button {
                if DiagnosticLiDARArchive.isEnabled && controller.pointCount >= 500 {
                    Task {
                        let snap = await controller.snapshotCompletedScan(
                            location: locationManager.currentLocation,
                            headingDegrees: locationManager.currentHeadingDegrees
                        )
                        DiagnosticLiDARArchive.archiveScan(snap, tag: "cancel")
                        controller.stopAndReleaseResources()
                        onCancel()
                    }
                } else {
                    controller.stopAndReleaseResources()
                    onCancel()
                }
            } label: {
                Text("Avbryt")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .foregroundStyle(.white)

            Picker("Mäthöjd", selection: $controller.heightMode) {
                ForEach(MeasurementHeightMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 9))

            Button {
                showFilterSheet = true
            } label: {
                Image(systemName: minFilterEnabled ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .font(.subheadline.weight(.semibold))
                    .padding(8)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .foregroundStyle(minFilterEnabled ? .yellow : .white)
            .accessibilityLabel("Diameterfilter")

            Button {
                controller.resetScan()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.subheadline.weight(.semibold))
                    .padding(8)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .foregroundStyle(.white)
            .accessibilityLabel("Börja om skanning")
        }
    }

    private var liveMeasurementCard: some View {
        let fit = controller.currentFit
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if controller.hasLockedBestFit {
                    Label("Bästa låst", systemImage: "lock.fill")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.22), in: Capsule())
                        .foregroundStyle(.green)
                } else {
                    Label(
                        fit.guidance == .noSuitableTrunkCandidate ? "Ingen stamkandidat" : fit.quality.rawValue,
                        systemImage: fit.guidance == .noSuitableTrunkCandidate ? "viewfinder.trianglebadge.exclamationmark" : qualityIcon(fit.quality)
                    )
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(
                        (fit.guidance == .noSuitableTrunkCandidate ? Color.orange : qualityColor(fit.quality)).opacity(0.22),
                        in: Capsule()
                    )
                    .foregroundStyle(fit.guidance == .noSuitableTrunkCandidate ? .orange : qualityColor(fit.quality))
                }

                Text("Tillförlitlighet \(fit.confidencePercent)%")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(confidenceColor(fit.confidencePercent).opacity(0.18), in: Capsule())
                    .foregroundStyle(confidenceColor(fit.confidencePercent))

                Spacer()

                Text(String(format: "%.1fm · %d vyer · %d pkt", controller.walkedDistanceMeters, controller.viewpointCount, controller.pointCount))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }

            // Confidence progress bar (0% when no suitable candidate)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.2))
                    Capsule()
                        .fill(confidenceColor(fit.confidencePercent))
                        .frame(width: max(0, geo.size.width * CGFloat(fit.confidencePercent) / 100.0))
                }
            }
            .frame(height: 5)

            if fit.isValid, let circ = fit.circumferenceCm, let diam = fit.diameterCm {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Stamomkrets (modell)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("\(Int(circ.rounded())) cm")
                                .font(.system(size: 32, weight: .bold, design: .rounded))
                            if let unc = fit.uncertaintyCm {
                                Text("±\(Int(unc.rounded())) cm")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Ø \(Int(diam.rounded())) cm")
                            .font(.headline.monospacedDigit())
                        if let h = fit.actualMeasurementHeightMeters {
                            Text(String(format: "Höjd %.2f m · %.0f°", h, fit.angularCoverageDegrees))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let sstWarn = fit.sstThresholdWarning {
                    Text(sstWarn)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                if let irreg = fit.irregularityNote {
                    Text(irreg)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            } else if case .belowMinimumDiameterFilter(let detected, let minD) = fit.guidance {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "line.3.horizontal.decrease.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Stam under minimifilter (Ø \(detected) cm < \(minD) cm)")
                                .font(.subheadline.weight(.semibold))
                            Text(fit.guidance.swedishMessage)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Button("Ändra eller stäng av diameterfilter") {
                        showFilterSheet = true
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 2)
            } else if fit.guidance == .noSuitableTrunkCandidate {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "nosign")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Inga lämpliga stamkandidater hittades")
                            .font(.subheadline.weight(.semibold))
                        if let reason = fit.rejectionReason {
                            Text("Orsak: \(reason). Rikta kameran mot en tydlig trädstam och markbas.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            if controller.hasLockedBestFit && fit.isValid {
                Text("Bästa hittills låst på stammen · skannar vidare i bakgrunden och uppdaterar bara vid bättre passning.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if fit.guidance != .noSuitableTrunkCandidate,
               case .belowMinimumDiameterFilter = fit.guidance {
                // Already shown above with filter action button
            } else if fit.guidance == .keepSweepingForCoverage && fit.angularCoverageDegrees > 0 {
                Text("Skannad båge: \(Int(fit.angularCoverageDegrees.rounded()))° – fånga hela stammens bredd framifrån eller svep lätt åt sidan.")
                    .font(.caption)
                    .foregroundStyle(.primary)
            } else if fit.guidance != .noSuitableTrunkCandidate {
                Text(fit.guidance.swedishMessage)
                    .font(.caption)
                    .foregroundStyle(.primary)
            }

            // Coverage legend, sensor fusion status & active diameter range
            HStack(spacing: 8) {
                legendDot(color: .green, label: "Skannat")
                legendDot(color: .cyan, label: "Cylinder")
                legendDot(color: .yellow, label: "Ring")
                Spacer()
                Text(sensorFusionLabel)
                    .foregroundStyle(.green)
                Text("·")
                Text(minFilterEnabled ? "Ø \(Int(minFilterDiameterCm))–490" : "Ø 10–490")
                    .monospacedDigit()
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var bottomActionBar: some View {
        HStack(spacing: 10) {
            Button {
                Task {
                    reviewScan = await controller.snapshotCompletedScan(
                        location: locationManager.currentLocation,
                        headingDegrees: locationManager.currentHeadingDegrees
                    )
                    show2DReview = true
                }
            } label: {
                Label("2D Snitt", systemImage: "circle.dashed")
                    .font(.subheadline.weight(.semibold))
                    .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            .tint(.white)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
            .disabled(controller.currentFit.slice == nil)

            Button {
                Task {
                    reviewScan = await controller.snapshotCompletedScan(
                        location: locationManager.currentLocation,
                        headingDegrees: locationManager.currentHeadingDegrees
                    )
                    show3DReview = true
                }
            } label: {
                Label("3D", systemImage: "cube.transparent")
                    .font(.subheadline.weight(.semibold))
                    .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            .tint(.white)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
            .disabled(controller.pointCount < 50)

            Button {
                Task {
                    let completed = await controller.snapshotCompletedScan(
                        location: locationManager.currentLocation,
                        headingDegrees: locationManager.currentHeadingDegrees
                    )
                    controller.stopAndReleaseResources()
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    onCommitCircumference(completed)
                }
            } label: {
                Label("Slutför", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(red: 0.13, green: 0.52, blue: 0.30))
            .disabled(!controller.currentFit.isValid)
        }
    }

    // MARK: - Fallback Views (Unsupported Hardware / Denied Permission)

    private var unsupportedDeviceView: some View {
        VStack(spacing: 18) {
            Image(systemName: "viewfinder.trianglebadge.exclamationmark")
                .font(.system(size: 54))
                .foregroundStyle(.secondary)
            Text("LiDAR saknas på denna enhet")
                .font(.title3.weight(.bold))
            Text("LiDAR-mätning kräver en iPhone Pro eller iPad Pro med LiDAR-skanner. Du kan alltid ange stamomkrets manuellt med måttband eller röstguide.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Tillbaka till manuell inmatning") { onCancel() }
                .buttonStyle(.borderedProminent)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    private var cameraDeniedView: some View {
        VStack(spacing: 18) {
            Image(systemName: "camera.fill")
                .font(.system(size: 52))
                .foregroundStyle(.orange)
            Text("Kameraåtkomst krävs för LiDAR")
                .font(.title3.weight(.bold))
            Text("Aktivera kameraåtkomst i iOS-inställningar för att mäta stammen med LiDAR, eller gå tillbaka och fyll i stamomkrets manuellt.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button("Tillbaka") { onCancel() }
                    .buttonStyle(.bordered)
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    Link("Öppna inställningar", destination: url)
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    // MARK: - Diameter Filter Sheet (Kvilleken + 10% upper limit, customizable lower filter)

    private var diameterFilterSheet: some View {
        NavigationStack {
            Form {
                Section("Nedre diameterfilter") {
                    Toggle("Filtrera bort klena stammar", isOn: $minFilterEnabled)

                    if minFilterEnabled {
                        let circ = Int((minFilterDiameterCm * .pi).rounded())
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Minsta diameter")
                                Spacer()
                                Text("Ø \(Int(minFilterDiameterCm)) cm (~\(circ) cm omkrets)")
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                            }
                            Slider(value: $minFilterDiameterCm, in: 10...120, step: 2)
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                presetChip("SST −20% (32 cm)", value: 32)
                                presetChip("SST Hålträd (40 cm)", value: 40)
                                presetChip("Jätteträd −20% (80 cm)", value: 80)
                                presetChip("Skogsbruk (16 cm)", value: 16)
                            }
                        }
                    } else {
                        Text("Fritt läge: mäter stammar ända ner till Ø 10 cm (~31 cm omkrets) så appen kan användas även för klenare träd.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Övre diametergräns (automatisk)") {
                    LabeledContent("Max diameter", value: "Ø 490 cm (~1 540 cm omkrets)")
                        .font(.subheadline.monospacedDigit())
                    Text("Baserad på Sveriges grövsta träd (Kvilleken / Rumskullaeken, ~14 m omkrets ≈ Ø 446 cm) + 10% marginal.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("LiDAR Diameterfilter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Klar") { showFilterSheet = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func presetChip(_ title: String, value: Double) -> some View {
        Button(title) {
            minFilterEnabled = true
            minFilterDiameterCm = value
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            abs(minFilterDiameterCm - value) < 0.5 && minFilterEnabled
                ? Color.accentColor.opacity(0.2)
                : Color(.tertiarySystemFill),
            in: Capsule()
        )
        .buttonStyle(.plain)
    }

    // MARK: - Helpers

    private func qualityColor(_ q: FitQuality) -> Color {
        switch q {
        case .insufficient: return .secondary
        case .provisional: return .orange
        case .good: return .green
        case .high: return .mint
        }
    }

    private func confidenceColor(_ pct: Int) -> Color {
        switch pct {
        case ..<1: return .secondary
        case ..<65: return .orange
        case ..<83: return .green
        default: return .mint
        }
    }

    private func qualityIcon(_ q: FitQuality) -> String {
        switch q {
        case .insufficient: return "hourglass"
        case .provisional: return "circle.dotted"
        case .good: return "checkmark.circle"
        case .high: return "checkmark.seal.fill"
        }
    }

    private var sensorFusionLabel: String {
        let hasRGB = (controller.latestRGBObservation?.confidence ?? 0) >= 0.55
        if hasRGB {
            return controller.isMeshSLAMActive ? "RGB+LiDAR+SLAM" : "RGB+LiDAR"
        }
        return controller.isMeshSLAMActive ? "IMU+SLAM+LiDAR" : "IMU+LiDAR"
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
        }
    }

    private func hudBanner(_ text: String, icon: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).font(.caption.weight(.medium))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
    }
}

private struct ARLiDARContainerView: UIViewRepresentable {
    let controller: LiDARScannerController

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.automaticallyUpdatesLighting = false
        view.preferredFramesPerSecond = 60
        controller.attach(arView: view)
        return view
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}
