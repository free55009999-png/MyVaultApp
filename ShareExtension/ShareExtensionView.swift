import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Clean Arabic Share Sheet UI that lets the user save shared Photos/Videos immediately
/// or choose/create a specific vault folder, using streaming AES-256-GCM encryption (~2MB RAM).
struct ShareExtensionView: View {
    let attachments: [SharedAttachmentDescriptor]
    let onDismiss: () -> Void
    let onCancel: () -> Void

    @State private var availableFolders: [ShareFolderManifestItem] = []
    @State private var selectedPhotoFolderId: String? = nil
    @State private var selectedVideoFolderId: String? = nil
    @State private var newPhotoFolderName: String = ""
    @State private var newVideoFolderName: String = ""
    @State private var createNewPhotoFolder: Bool = false
    @State private var createNewVideoFolder: Bool = false

    @State private var isSaving: Bool = false
    @State private var savedCount: Int = 0
    @State private var didFinishSuccessfully: Bool = false
    @State private var errorMessage: String? = nil
    @State private var vaultReady: Bool = true

    private var photoCount: Int { attachments.filter { $0.kind == .photo }.count }
    private var videoCount: Int { attachments.filter { $0.kind == .video }.count }
    private var photoFolders: [ShareFolderManifestItem] { availableFolders.filter { $0.kind == .photo } }
    private var videoFolders: [ShareFolderManifestItem] { availableFolders.filter { $0.kind == .video } }

    var body: some View {
        NavigationStack {
            Group {
                if !vaultReady {
                    notReadyView
                } else if attachments.isEmpty {
                    emptyAttachmentsView
                } else if didFinishSuccessfully {
                    successView
                } else {
                    selectionFormView
                }
            }
            .navigationTitle("حفظ في مفكرتي")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !isSaving && !didFinishSuccessfully {
                        Button("إلغاء") { onCancel() }
                    }
                }
            }
        }
        .onAppear {
            vaultReady = VaultInboxService.canAcceptSharedItems()
            availableFolders = VaultInboxService.loadAvailableFoldersManifest()
        }
    }

    // MARK: - Main Folder Selection & Instant Save View

    private var selectionFormView: some View {
        VStack(spacing: 0) {
            Form {
                // Summary Header
                Section {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.blue.opacity(0.14))
                                .frame(width: 46, height: 46)
                            Image(systemName: videoCount > 0 && photoCount == 0 ? "film.fill" : "photo.on.rectangle.angled")
                                .font(.title3.weight(.semibold))
                                .foregroundColor(.blue)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(summaryTitle)
                                .font(.headline)
                            Text("سيتم تشفير الملفات وحفظها مباشرة داخل التطبيق بأمان")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                // Photo Destination Picker (if photos are shared)
                if photoCount > 0 {
                    Section("مجلد حفظ الصور (\(photoCount))") {
                        folderChoiceRow(
                            title: "القائمة الرئيسية للصور (حفظ سريع)",
                            icon: "tray.fill",
                            color: .orange,
                            isSelected: !createNewPhotoFolder && selectedPhotoFolderId == nil
                        ) {
                            createNewPhotoFolder = false
                            selectedPhotoFolderId = nil
                        }

                        ForEach(photoFolders) { folder in
                            folderChoiceRow(
                                title: folder.name,
                                icon: folder.iconName,
                                color: Color(hex: folder.colorHex) ?? .blue,
                                isSelected: !createNewPhotoFolder && selectedPhotoFolderId == folder.id
                            ) {
                                createNewPhotoFolder = false
                                selectedPhotoFolderId = folder.id
                            }
                        }

                        Button {
                            createNewPhotoFolder.toggle()
                            if createNewPhotoFolder { selectedPhotoFolderId = nil }
                        } label: {
                            HStack {
                                Image(systemName: "folder.badge.plus")
                                    .foregroundColor(.blue)
                                Text("إنشاء مجلد صور جديد")
                                    .foregroundColor(.blue)
                                Spacer()
                                if createNewPhotoFolder {
                                    Image(systemName: "checkmark").foregroundColor(.blue)
                                }
                            }
                        }

                        if createNewPhotoFolder {
                            TextField("اكتب اسم مجلد الصور الجديد...", text: $newPhotoFolderName)
                        }
                    }
                }

                // Video Destination Picker (if videos are shared)
                if videoCount > 0 {
                    Section("مجلد حفظ الفيديو (\(videoCount))") {
                        folderChoiceRow(
                            title: "القائمة الرئيسية للفيديو (حفظ سريع)",
                            icon: "tray.fill",
                            color: .orange,
                            isSelected: !createNewVideoFolder && selectedVideoFolderId == nil
                        ) {
                            createNewVideoFolder = false
                            selectedVideoFolderId = nil
                        }

                        ForEach(videoFolders) { folder in
                            folderChoiceRow(
                                title: folder.name,
                                icon: folder.iconName,
                                color: Color(hex: folder.colorHex) ?? .purple,
                                isSelected: !createNewVideoFolder && selectedVideoFolderId == folder.id
                            ) {
                                createNewVideoFolder = false
                                selectedVideoFolderId = folder.id
                            }
                        }

                        Button {
                            createNewVideoFolder.toggle()
                            if createNewVideoFolder { selectedVideoFolderId = nil }
                        } label: {
                            HStack {
                                Image(systemName: "folder.badge.plus")
                                    .foregroundColor(.purple)
                                Text("إنشاء مجلد فيديو جديد")
                                    .foregroundColor(.purple)
                                Spacer()
                                if createNewVideoFolder {
                                    Image(systemName: "checkmark").foregroundColor(.purple)
                                }
                            }
                        }

                        if createNewVideoFolder {
                            TextField("اكتب اسم مجلد الفيديو الجديد...", text: $newVideoFolderName)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }
            }

            // Bottom Save Button / Live Progress
            VStack(spacing: 10) {
                if isSaving {
                    VStack(spacing: 8) {
                        ProgressView(value: Double(savedCount), total: Double(max(1, attachments.count)))
                            .tint(.blue)
                        Text("جاري التشفير والحفظ (\(savedCount) من \(attachments.count))...")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 6)
                } else {
                    Button {
                        startSavingAll()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "lock.shield.fill")
                            Text("حفظ الآن (\(attachments.count))")
                                .font(.headline)
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color(red: 0.16, green: 0.56, blue: 0.96))
                        )
                    }
                }
            }
            .padding(16)
            .background(Color(UIColor.systemGroupedBackground))
        }
    }

    private func folderChoiceRow(
        title: String,
        icon: String,
        color: Color,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .foregroundColor(color)
                    .frame(width: 22)
                Text(title)
                    .foregroundColor(.primary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.blue)
                }
            }
        }
    }

    private var summaryTitle: String {
        if photoCount > 0 && videoCount > 0 {
            return "\(photoCount) صور و \(videoCount) فيديو"
        } else if photoCount > 0 {
            return photoCount == 1 ? "صورة واحدة جاهزة للحفظ" : "\(photoCount) صور جاهزة للحفظ"
        } else {
            return videoCount == 1 ? "فيديو واحد جاهز للحفظ" : "\(videoCount) فيديوهات جاهزة للحفظ"
        }
    }

    // MARK: - Secondary States

    private var successView: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 62))
                .foregroundColor(.green)
            Text("تم التشفير والحفظ بنجاح")
                .font(.title3.weight(.bold))
            Text("تم حفظ \(savedCount) عناصر بأمان؛ ستجدها فور فتحك للخزنة داخل «مفكرتي».")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            Button("تم") { onDismiss() }
                .buttonStyle(.borderedProminent)
                .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var notReadyView: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.trianglebadge.exclamationmark")
                .font(.system(size: 52))
                .foregroundColor(.orange)
            Text("يرجى إعداد التطبيق أولاً")
                .font(.headline)
            Text("افتح تطبيق «مفكرتي» مرة واحدة وأنشئ كلمة سر الخزنة لتفعيل الاستقبال المباشر من معرض الصور.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            Button("إغلاق") { onCancel() }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyAttachmentsView: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.badge.exclamationmark")
                .font(.system(size: 46))
                .foregroundColor(.secondary)
            Text("لم يتم العثور على صور أو فيديوهات مدعومة")
                .font(.headline)
            Button("إغلاق") { onCancel() }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Sequential Low-Memory Streaming Save

    private func startSavingAll() {
        isSaving = true
        savedCount = 0
        errorMessage = nil

        let chosenPhotoFolderId = createNewPhotoFolder ? nil : selectedPhotoFolderId
        let chosenVideoFolderId = createNewVideoFolder ? nil : selectedVideoFolderId
        let reqPhotoNewName = createNewPhotoFolder ? newPhotoFolderName.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let reqVideoNewName = createNewVideoFolder ? newVideoFolderName.trimmingCharacters(in: .whitespacesAndNewlines) : nil

        Task {
            var succeeded = 0
            var lastErr: Error?

            for attachment in attachments {
                let folderId = (attachment.kind == .photo) ? chosenPhotoFolderId : chosenVideoFolderId
                let newName = (attachment.kind == .photo) ? reqPhotoNewName : reqVideoNewName

                do {
                    try await ingestSingleAttachment(
                        attachment,
                        targetFolderId: folderId,
                        requestedNewFolderName: newName
                    )
                    succeeded += 1
                    savedCount = succeeded
                } catch {
                    lastErr = error
                }
            }

            isSaving = false
            if succeeded > 0 {
                withAnimation { didFinishSuccessfully = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.15) {
                    onDismiss()
                }
            } else {
                errorMessage = lastErr?.localizedDescription ?? "تعذر حفظ الملفات المشاركة"
            }
        }
    }

    /// Loads each shared file representation and encrypts it inside the callback before iOS deletes the temporary file.
    private func ingestSingleAttachment(
        _ descriptor: SharedAttachmentDescriptor,
        targetFolderId: String?,
        requestedNewFolderName: String?
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            descriptor.provider.loadFileRepresentation(forTypeIdentifier: descriptor.typeIdentifier) { tempURL, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let tempURL else {
                    continuation.resume(throwing: NSError(domain: "ShareExtension", code: -1, userInfo: [NSLocalizedDescriptionKey: "تعذر الوصول إلى الملف المشارك"]))
                    return
                }

                // Copy to a short-lived local staging file inside Temp so async video processing completes safely
                // even after loadFileRepresentation returns.
                do {
                    try VaultConfiguration.ensureDirectoriesExist()
                    let ext = tempURL.pathExtension.isEmpty ? (descriptor.kind == .photo ? "jpg" : "mp4") : tempURL.pathExtension.lowercased()
                    let localCopy = VaultConfiguration.tempDirectoryURL
                        .appendingPathComponent("share_stage_\(UUID().uuidString).\(ext)")
                    try FileManager.default.copyItem(at: tempURL, to: localCopy)

                    let suggested = descriptor.provider.suggestedName ?? tempURL.deletingPathExtension().lastPathComponent
                    let originalName = "\(suggested).\(ext)"

                    Task.detached(priority: .userInitiated) {
                        defer { try? FileManager.default.removeItem(at: localCopy) }
                        do {
                            try await VaultInboxService.stageSharedMedia(
                                sourceURL: localCopy,
                                kind: descriptor.kind,
                                originalFilename: originalName,
                                targetFolderId: targetFolderId,
                                requestedNewFolderName: requestedNewFolderName
                            )
                            continuation.resume()
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
