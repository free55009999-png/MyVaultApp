import Foundation
import Photos
import PhotosUI
import SwiftUI
import CryptoKit
import UniformTypeIdentifiers

/// Handles exporting decrypted copies back to the iPhone Photos Library (always keeping the original in the vault)
/// and importing photos/videos via PHPickerViewController with low-memory file streaming.
enum PhotoLibraryService {
    enum PhotoError: LocalizedError {
        case permissionDenied
        case exportFailed(String)

        var errorDescription: String? {
            switch self {
            case .permissionDenied:
                return "يرجى السماح للتطبيق بإضافة الصور في إعدادات الآيفون ← الخصوصية ← الصور"
            case .exportFailed(let reason):
                return "تعذر الحفظ إلى معرض الصور: \(reason)"
            }
        }
    }

    static func ensureAddOnlyPermission() async throws {
        let current = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        switch current {
        case .authorized, .limited:
            return
        case .notDetermined:
            let granted = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            if granted == .authorized || granted == .limited {
                return
            }
            throw PhotoError.permissionDenied
        default:
            throw PhotoError.permissionDenied
        }
    }

    /// Saves a decrypted copy of a vault photo or video directly into the iOS Photos app.
    /// The original encrypted copy inside the vault remains completely untouched.
    static func saveCopyToPhotos(item: VaultMediaItem, masterKey: SymmetricKey) async throws {
        try await ensureAddOnlyPermission()
        try VaultConfiguration.ensureDirectoriesExist()

        let fileKey = try VaultKeyManager.shared.unwrapFileKey(item.wrappedItemKey, with: masterKey)
        let ext = item.fileExtension.isEmpty ? (item.kind == .photo ? "jpg" : "mp4") : item.fileExtension
        let tempExportURL = VaultConfiguration.tempDirectoryURL
            .appendingPathComponent("export_\(UUID().uuidString).\(ext)")

        defer {
            try? FileManager.default.removeItem(at: tempExportURL)
        }

        try StreamingVaultCipher.decryptFile(
            sourceURL: item.encryptedFileURL,
            destinationURL: tempExportURL,
            key: fileKey
        )

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges({
                switch item.kind {
                case .photo:
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, fileURL: tempExportURL, options: nil)
                case .video:
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .video, fileURL: tempExportURL, options: nil)
                }
            }, completionHandler: { success, error in
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: error ?? PhotoError.exportFailed("خطأ غير معروف"))
                }
            })
        }
    }
}

// MARK: - PHPicker SwiftUI Bridge (Multi-Select Photo or Video Importer)

struct PickedMediaFile {
    let tempURL: URL
    let kind: MediaKind
    let suggestedName: String
}

struct VaultMediaPickerView: UIViewControllerRepresentable {
    let kind: MediaKind
    let selectionLimit: Int
    let onPicked: ([PickedMediaFile]) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(kind: kind, onPicked: onPicked, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.selectionLimit = selectionLimit
        config.preferredAssetRepresentationMode = .current
        config.filter = (kind == .photo) ? .images : .videos

        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let kind: MediaKind
        let onPicked: ([PickedMediaFile]) -> Void
        let onCancel: () -> Void

        init(kind: MediaKind, onPicked: @escaping ([PickedMediaFile]) -> Void, onCancel: @escaping () -> Void) {
            self.kind = kind
            self.onPicked = onPicked
            self.onCancel = onCancel
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard !results.isEmpty else {
                onCancel()
                return
            }

            Task.detached(priority: .userInitiated) { [kind, onPicked] in
                try? VaultConfiguration.ensureDirectoriesExist()
                var pickedFiles: [PickedMediaFile] = []

                for result in results {
                    let provider = result.itemProvider
                    let targetType: UTType = (kind == .photo) ? .image : .movie
                    let typeId = Self.bestMatchingTypeIdentifier(for: provider, preferred: targetType)
                    guard let typeId else { continue }

                    if let copiedURL = await Self.copyFileRepresentation(from: provider, typeIdentifier: typeId, kind: kind) {
                        let suggested = provider.suggestedName ?? copiedURL.deletingPathExtension().lastPathComponent
                        pickedFiles.append(PickedMediaFile(
                            tempURL: copiedURL,
                            kind: kind,
                            suggestedName: "\(suggested).\(copiedURL.pathExtension)"
                        ))
                    }
                }

                await MainActor.run {
                    onPicked(pickedFiles)
                }
            }
        }

        private static func bestMatchingTypeIdentifier(for provider: NSItemProvider, preferred: UTType) -> String? {
            if provider.hasItemConformingToTypeIdentifier(preferred.identifier) {
                return preferred.identifier
            }
            for id in provider.registeredTypeIdentifiers {
                if let ut = UTType(id), ut.conforms(to: preferred) {
                    return id
                }
            }
            return nil
        }

        private static func copyFileRepresentation(from provider: NSItemProvider, typeIdentifier: String, kind: MediaKind) async -> URL? {
            await withCheckedContinuation { continuation in
                provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                    guard let url else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let ext = url.pathExtension.isEmpty ? (kind == .photo ? "jpg" : "mp4") : url.pathExtension.lowercased()
                    let dst = VaultConfiguration.tempDirectoryURL
                        .appendingPathComponent("pick_\(UUID().uuidString).\(ext)")
                    do {
                        try FileManager.default.copyItem(at: url, to: dst)
                        continuation.resume(returning: dst)
                    } catch {
                        continuation.resume(returning: nil)
                    }
                }
            }
        }
    }
}
