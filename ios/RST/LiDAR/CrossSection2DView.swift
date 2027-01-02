import RSTLiDARCore
import SwiftUI

/// Primary measurement review view (Issue #8 §3):
/// Orthographic 2D transverse cross-section viewed down the fitted `stemAxis`,
/// clearly distinguishing LiDAR-measured arcs from mathematically inferred (unseen) arcs!
struct CrossSection2DView: View {
    let scan: CompletedLiDARScan
    let sessionCache: ScanSessionCache
    let onOpen3D: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero
    @State private var lasExportURL: URL?
    @State private var metadataExportURL: URL?
    @State private var exportError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if let slice = scan.fit.slice {
                        sliceCanvasCard(slice: slice)
                        metricsSummaryCard(slice: slice)
                    } else {
                        ContentUnavailableView(
                            "Inget giltigt tvärsnitt",
                            systemImage: "circle.slash",
                            description: Text("Skanna stammen längre så att ett stabilt tvärsnitt kan beräknas.")
                        )
                    }
                    exportActionsCard
                }
                .padding(14)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("2D Tvärsnitt (LiDAR)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Stäng") { dismiss() }
                }
                if let onOpen3D {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            onOpen3D()
                        } label: {
                            Label("3D-vy", systemImage: "cube.transparent")
                        }
                    }
                }
            }
            .alert("LAS-exportfel", isPresented: .constant(exportError != nil)) {
                Button("OK") { exportError = nil }
            } message: {
                Text(exportError ?? "")
            }
        }
    }

    // MARK: - Orthographic 2D Transverse Slice Canvas

    private func sliceCanvasCard(slice: CrossSectionSlice) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(String(format: "Höjd: %.2f m (skiva ±%.0f cm)", slice.measurementHeightMeters, slice.sliceThicknessMeters * 50.0))
                    .font(.caption.weight(.semibold))
                Spacer()
                Button("Återställ zoom") {
                    zoomScale = 1.0
                    lastZoomScale = 1.0
                    panOffset = .zero
                    lastPanOffset = .zero
                }
                .font(.caption2)
            }

            Canvas { ctx, size in
                let centerScreen = CGPoint(x: size.width / 2 + panOffset.width, y: size.height / 2 + panOffset.height)
                let extentMeters = max(slice.radiusMeters * 2.9, 0.5)
                let pixelsPerMeter = (min(size.width, size.height) / CGFloat(extentMeters)) * zoomScale

                func toScreen(_ p: SIMD2<Double>) -> CGPoint {
                    let dx = (p.x - slice.center2D.x) * Double(pixelsPerMeter)
                    let dy = -(p.y - slice.center2D.y) * Double(pixelsPerMeter)
                    return CGPoint(x: centerScreen.x + CGFloat(dx), y: centerScreen.y + CGFloat(dy))
                }

                // 1. Subtle 20 cm metric grid
                let gridStepM = slice.radiusMeters > 0.7 ? 0.5 : 0.2
                let gridStepPx = CGFloat(gridStepM) * pixelsPerMeter
                if gridStepPx >= 14 {
                    var gridPath = Path()
                    var gx = centerScreen.x.truncatingRemainder(dividingBy: gridStepPx)
                    while gx < size.width {
                        gridPath.move(to: CGPoint(x: gx, y: 0))
                        gridPath.addLine(to: CGPoint(x: gx, y: size.height))
                        gx += gridStepPx
                    }
                    var gy = centerScreen.y.truncatingRemainder(dividingBy: gridStepPx)
                    while gy < size.height {
                        gridPath.move(to: CGPoint(x: 0, y: gy))
                        gridPath.addLine(to: CGPoint(x: size.width, y: gy))
                        gy += gridStepPx
                    }
                    ctx.stroke(gridPath, with: .color(.secondary.opacity(0.16)), lineWidth: 0.7)
                }

                let rPx = CGFloat(slice.radiusMeters) * pixelsPerMeter

                // 2. Mathematically INFERRED (unseen) arcs — dashed contrasting orange (NEVER solid!)
                for arc in slice.inferredArcs {
                    var p = Path()
                    p.addArc(
                        center: centerScreen,
                        radius: rPx,
                        startAngle: .radians(-arc.startRadians),
                        endAngle: .radians(-arc.endRadians),
                        clockwise: true
                    )
                    ctx.stroke(
                        p,
                        with: .color(.orange.opacity(0.75)),
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [7, 6])
                    )
                }

                // 3. LiDAR MEASURED arcs — thick solid emerald green!
                for arc in slice.measuredArcs {
                    var p = Path()
                    p.addArc(
                        center: centerScreen,
                        radius: rPx,
                        startAngle: .radians(-arc.startRadians),
                        endAngle: .radians(-arc.endRadians),
                        clockwise: true
                    )
                    ctx.stroke(
                        p,
                        with: .color(Color(red: 0.10, green: 0.62, blue: 0.34)),
                        style: StrokeStyle(lineWidth: 4.5, lineCap: .round)
                    )
                }

                // 4. Diameter line & fitted center crosshair
                var diamPath = Path()
                diamPath.move(to: CGPoint(x: centerScreen.x - rPx, y: centerScreen.y))
                diamPath.addLine(to: CGPoint(x: centerScreen.x + rPx, y: centerScreen.y))
                ctx.stroke(diamPath, with: .color(.blue.opacity(0.65)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))

                var cross = Path()
                cross.move(to: CGPoint(x: centerScreen.x - 7, y: centerScreen.y))
                cross.addLine(to: CGPoint(x: centerScreen.x + 7, y: centerScreen.y))
                cross.move(to: CGPoint(x: centerScreen.x, y: centerScreen.y - 7))
                cross.addLine(to: CGPoint(x: centerScreen.x, y: centerScreen.y + 7))
                ctx.stroke(cross, with: .color(.blue), lineWidth: 1.8)

                // 5. Outlier measured points (faded red crosses)
                for pt in slice.outlierPoints2D {
                    let s = toScreen(pt)
                    var xPath = Path()
                    xPath.move(to: CGPoint(x: s.x - 3, y: s.y - 3))
                    xPath.addLine(to: CGPoint(x: s.x + 3, y: s.y + 3))
                    xPath.move(to: CGPoint(x: s.x + 3, y: s.y - 3))
                    xPath.addLine(to: CGPoint(x: s.x - 3, y: s.y + 3))
                    ctx.stroke(xPath, with: .color(.red.opacity(0.45)), lineWidth: 1.1)
                }

                // 6. Actual LiDAR inlier points (dark emerald filled dots)
                for pt in slice.inlierPoints2D {
                    let s = toScreen(pt)
                    let rect = CGRect(x: s.x - 2.6, y: s.y - 2.6, width: 5.2, height: 5.2)
                    ctx.fill(Path(ellipseIn: rect), with: .color(Color(red: 0.05, green: 0.35, blue: 0.18)))
                }

                // 7. Metric scale bar in bottom-left
                let scaleMeters = slice.radiusMeters > 0.6 ? 0.5 : 0.2
                let barPx = CGFloat(scaleMeters) * pixelsPerMeter
                let barStart = CGPoint(x: 16, y: size.height - 18)
                var bar = Path()
                bar.move(to: barStart)
                bar.addLine(to: CGPoint(x: barStart.x + barPx, y: barStart.y))
                bar.move(to: CGPoint(x: barStart.x, y: barStart.y - 5))
                bar.addLine(to: CGPoint(x: barStart.x, y: barStart.y + 5))
                bar.move(to: CGPoint(x: barStart.x + barPx, y: barStart.y - 5))
                bar.addLine(to: CGPoint(x: barStart.x + barPx, y: barStart.y + 5))
                ctx.stroke(bar, with: .color(.primary), lineWidth: 2)
                ctx.draw(
                    Text("\(Int(scaleMeters * 100)) cm").font(.caption2.weight(.bold)),
                    at: CGPoint(x: barStart.x + barPx / 2, y: barStart.y - 12)
                )
            }
            .frame(height: 300)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 12))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .gesture(
                MagnificationGesture()
                    .onChanged { val in zoomScale = min(4.0, max(0.5, lastZoomScale * val)) }
                    .onEnded { _ in lastZoomScale = zoomScale }
            )
            .simultaneousGesture(
                DragGesture()
                    .onChanged { val in
                        panOffset = CGSize(width: lastPanOffset.width + val.translation.width,
                                           height: lastPanOffset.height + val.translation.height)
                    }
                    .onEnded { _ in lastPanOffset = panOffset }
            )

            // Explicit Legend separating measured vs inferred geometry
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).fill(Color(red: 0.10, green: 0.62, blue: 0.34)).frame(width: 14, height: 4)
                    Text("Uppmätt båge")
                }
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).stroke(.orange, style: StrokeStyle(lineWidth: 2, dash: [4, 3])).frame(width: 14, height: 2)
                    Text("Beräknad båge (ej skannad)")
                }
                HStack(spacing: 4) {
                    Circle().fill(Color(red: 0.05, green: 0.35, blue: 0.18)).frame(width: 6, height: 6)
                    Text("LiDAR-inliers (\(slice.inlierPoints2D.count))")
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func metricsSummaryCard(slice: CrossSectionSlice) -> some View {
        let fit = scan.fit
        return VStack(alignment: .leading, spacing: 8) {
            Text("Mätresultat & Kvalitet")
                .font(.headline)

            if let circ = fit.circumferenceCm, let diam = fit.diameterCm {
                row("Modellomkrets (π × Ø)", "\(Int(circ.rounded())) cm" + (fit.uncertaintyCm.map { " (±\(Int($0.rounded())) cm)" } ?? ""))
                row("Diameter (Ø)", String(format: "%.1f cm", diam))
            }
            if let obsArc = fit.observedArcLengthCm {
                row("Faktiskt skannad båglängd", String(format: "%.0f cm (%.0f° av 360°)", obsArc, slice.angularCoverageDegrees))
            }
            row("Mätmetod & höjd", "\(fit.heightMode.rawValue) → \(String(format: "%.2f m", slice.measurementHeightMeters))")
            row("Tillförlitlighet & kvalitet", "\(fit.confidencePercent)% (\(fit.quality.rawValue)) · \(fit.independentViewpoints) vyer")
            if let rms = fit.residualRMSCm {
                row("Radiell avvikelse (RMS)", String(format: "%.1f cm", rms))
            }
            if let tilt = fit.stemTiltDegrees {
                row("Stamlutning", String(format: "%.1f°", tilt))
            }
            row("Skannade punkter (totalt)", "\(scan.measuredPoints.count) st")
            if let tFirst = scan.timeToFirstEstimateSeconds {
                row("Tid till första estimat / totalt", String(format: "%.1f s / %.1f s", tFirst, scan.scanDurationSeconds))
            }

            if let warn = fit.sstThresholdWarning {
                Text(warn)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                    .padding(.top, 4)
            }
            if let irreg = fit.irregularityNote {
                Text(irreg)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var exportActionsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Exportera punktmoln (valfritt)")
                .font(.headline)
            Text("Exporterar okomprimerad LAS 1.2 i lokalt metriskt skanningskoordinatsystem (ej georefererat). Innehåller ENDAST uppmätta LiDAR-punkter – ej virtuell cylinder eller beräknad båge.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            if let lasURL = lasExportURL {
                ShareLink(item: lasURL) {
                    Label("Dela / Spara \(lasURL.lastPathComponent)", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)

                if let metaURL = metadataExportURL {
                    ShareLink(item: metaURL) {
                        Label("Dela mätmetadata (JSON)", systemImage: "doc.text")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                Button {
                    Task { await prepareLASExport() }
                } label: {
                    Label("Skapa LAS 1.2-fil (\(scan.measuredPoints.count) punkter)", systemImage: "arrow.down.doc.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .disabled(scan.measuredPoints.isEmpty)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func prepareLASExport() async {
        do {
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "yyyyMMdd_HHmmss"
            let stamp = fmt.string(from: scan.capturedAt)
            let lasURL = try await sessionCache.writeWorkingLAS(
                points: scan.measuredPoints,
                filename: "SkyddsvardaTrad_LiDAR_\(stamp).las"
            )
            let metaURL = try await sessionCache.writeWorkingMetadata(
                fit: scan.fit,
                pointCount: scan.measuredPoints.count,
                telemetry: scan.telemetry,
                filename: "SkyddsvardaTrad_LiDAR_\(stamp)_metadata.json"
            )
            lasExportURL = lasURL
            metadataExportURL = metaURL
        } catch {
            exportError = error.localizedDescription
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Text(v).font(.caption.weight(.semibold)).multilineTextAlignment(.trailing)
        }
    }
}
