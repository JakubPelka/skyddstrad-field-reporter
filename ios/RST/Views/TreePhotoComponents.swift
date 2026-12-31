import AVFoundation
import PhotosUI
import SwiftUI
import UIKit

/// Card embedded in `FieldCaptureView` to take or pick one or more photos and bind them
/// directly to the active tree point (`model.currentDraft`).
struct TreePhotosCard: View {
    @ObservedObject var model: RSTViewModel

    @State private var showCamera = false
    @State private var cameraPermissionAlert = false
    @State private var selectedPickerItems: [PhotosPickerItem] = []
    @State private var previewFilename: String?
    @State private var photoError: String?

    private var filenames: [String] {
        model.currentDraft.photoFilenames
    }

    private var shareURLs: [URL] {
        TreePhotoStore.existingPhotoURLs(for: model.currentDraft)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Foton på trädet (\(filenames.count))", systemImage: "camera.fill")
                    .font(.headline)
                Spacer()
                if model.currentDraft.latitude != nil && model.currentDraft.longitude != nil {
                    Label("Geotaggas", systemImage: "location.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                }
            }

            HStack(spacing: 8) {
                Button {
                    openCameraWithPermissionCheck()
                } label: {
                    Label("Ta foto", systemImage: "camera")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.13, green: 0.42, blue: 0.27))

                PhotosPicker(
                    selection: $selectedPickerItems,
                    maxSelectionCount: 10,
                    matching: .images,
                    photoLibrary: .shared()
                ) {
                    Label("Välj bilder", systemImage: "photo.on.rectangle.angled")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.bordered)
            }

            if !filenames.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(filenames, id: \.self) { filename in
                            ZStack(alignment: .topTrailing) {
                                Button {
                                    previewFilename = filename
                                } label: {
                                    if let thumb = TreePhotoStore.loadThumbnail(filename: filename, draftID: model.currentDraft.id, maxPixelSize: 280) {
                                        Image(uiImage: thumb)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 92, height: 92)
                                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    } else {
                                        RoundedRectangle(cornerRadius: 10)
                                            .fill(Color.secondary.opacity(0.18))
                                            .frame(width: 92, height: 92)
                                            .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
                                    }
                                }
                                .buttonStyle(.plain)

                                Button {
                                    model.removePhoto(filename: filename)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.callout)
                                        .foregroundStyle(.white, Color.black.opacity(0.65))
                                        .padding(4)
                                }
                                .accessibilityLabel("Ta bort foto")
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }

                if !shareURLs.isEmpty {
                    ShareLink(items: shareURLs) {
                        Label("Dela / spara foton (\(shareURLs.count))", systemImage: "square.and.arrow.up")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                Text("Fota stammen, håligheter eller kronan. Bilderna sparas lokalt kopplade till trädpunkten (med EXIF-koordinater när position är låst).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let photoError {
                Text(photoError)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .fullScreenCover(isPresented: $showCamera) {
            TreeCameraPickerSheet { capturedImage in
                showCamera = false
                do {
                    try model.attachPhoto(capturedImage)
                    photoError = nil
                } catch {
                    photoError = error.localizedDescription
                }
            } onCancel: {
                showCamera = false
            }
            .ignoresSafeArea()
        }
        .sheet(item: Binding(
            get: { previewFilename.map { IdentifiablePhotoName(filename: $0) } },
            set: { previewFilename = $0?.filename }
        )) { item in
            TreePhotoPreviewSheet(
                draft: model.currentDraft,
                filename: item.filename,
                onDelete: {
                    model.removePhoto(filename: item.filename)
                    previewFilename = nil
                }
            )
        }
        .onChange(of: selectedPickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        do {
                            try model.attachPhoto(image)
                        } catch {
                            photoError = error.localizedDescription
                        }
                    }
                }
                selectedPickerItems = []
            }
        }
        .alert("Kameraåtkomst saknas", isPresented: $cameraPermissionAlert) {
            Button("Avbryt", role: .cancel) {}
            if let url = URL(string: UIApplication.openSettingsURLString) {
                Link("Öppna inställningar", destination: url)
            }
        } message: {
            Text("Aktivera kameraåtkomst i iOS-inställningar för att fota träd direkt i appen, eller välj befintliga bilder från bildbiblioteket.")
        }
    }

    private func openCameraWithPermissionCheck() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            photoError = "Kameran är inte tillgänglig på denna enhet."
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            showCamera = true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor in
                    if granted {
                        showCamera = true
                    } else {
                        cameraPermissionAlert = true
                    }
                }
            }
        case .denied, .restricted:
            cameraPermissionAlert = true
        @unknown default:
            cameraPermissionAlert = true
        }
    }
}

private struct IdentifiablePhotoName: Identifiable {
    let filename: String
    var id: String { filename }
}

/// Full-screen photo preview sheet with metadata, ShareLink, and delete action.
private struct TreePhotoPreviewSheet: View {
    let draft: TreeDraft
    let filename: String
    let onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let image = TreePhotoStore.loadImage(filename: filename, draftID: draft.id) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                } else {
                    ContentUnavailableView("Bild saknas", systemImage: "photo.badge.exclamationmark")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(draft.species.isEmpty ? "Trädpunkt" : draft.species)
                        .font(.headline)
                    HStack(spacing: 8) {
                        if !draft.localName.isEmpty {
                            Label(draft.localName, systemImage: "mappin")
                        }
                        if let lat = draft.latitude, let lon = draft.longitude {
                            Text(String(format: "%.5f, %.5f", lat, lon))
                                .monospacedDigit()
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Text(filename)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
            }
            .padding(14)
            .navigationTitle("Trädfoto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Stäng") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    let url = TreePhotoStore.fileURL(filename: filename, draftID: draft.id)
                    if FileManager.default.fileExists(atPath: url.path) {
                        ShareLink(item: url) {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                    Button(role: .destructive) {
                        onDelete()
                    } label: {
                        Image(systemName: "trash")
                    }
                }
            }
        }
    }
}

/// Native iOS camera capture wrapper.
private struct TreeCameraPickerSheet: UIViewControllerRepresentable {
    let onCapture: (UIImage) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCapture: onCapture, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let onCapture: (UIImage) -> Void
        let onCancel: () -> Void

        init(onCapture: @escaping (UIImage) -> Void, onCancel: @escaping () -> Void) {
            self.onCapture = onCapture
            self.onCancel = onCancel
        }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage {
                onCapture(img)
            } else {
                onCancel()
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onCancel()
        }
    }
}
