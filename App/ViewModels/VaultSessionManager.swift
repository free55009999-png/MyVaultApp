import Foundation
import SwiftUI
import CryptoKit
import UIKit

/// Central session & vault state coordinator.
/// Holds the Master Encryption Key in memory ONLY while unlocked and scrubs it immediately upon lock/background.
@MainActor
final class VaultSessionManager: ObservableObject {
    @Published var isInitialized: Bool = false
    @Published var isUnlocked: Bool = false
    @Published var showLockGateway: Bool = false
    @Published var isPrivacyCurtainVisible: Bool = false

    @Published var settings: VaultSettings = VaultSettings()
    @Published var photoFolders: [VaultFolder] = []
    @Published var videoFolders: [VaultFolder] = []
    @Published var totalPhotoCount: Int = 0
    @Published var totalVideoCount: Int = 0
    @Published var lastRefreshToken: UUID = UUID()

    // Busy & progress overlay
    @Published var isBusy: Bool = false
    @Published var busyMessage: String = ""
    @Published var busyProgress: Double? = nil

    // Non-intrusive toast feedback
    @Published var toastMessage: String? = nil
    @Published var toastIsError: Bool = false

    private(set) var masterKey: SymmetricKey?
    private var backgroundTimestamp: Date?
    private var toastDismissTask: Task<Void, Never>?

    init() {
        try? VaultConfiguration.ensureDirectoriesExist()
        VaultConfiguration.purgeTemporaryFiles()
        loadSettings()
        isInitialized = VaultKeyManager.shared.isVaultInitialized
        if isInitialized && settings.openDirectlyToLockScreen {
            showLockGateway = true
        }
    }

    // MARK: - Settings Persistence

    func loadSettings() {
        if let data = try? Data(contentsOf: VaultConfiguration.settingsURL),
           let decoded = try? JSONDecoder().decode(VaultSettings.self, from: data) {
            settings = decoded
        }
    }

    func saveSettings() {
        try? VaultConfiguration.ensureDirectoriesExist()
        if let data = try? JSONEncoder().encode(settings) {
            try? data.write(to: VaultConfiguration.settingsURL, options: [.atomic])
        }
        VaultDatabase.shared.syncShareFoldersManifest(enabled: settings.showFoldersInShareExtension)
        if let key = masterKey {
            let allowBioOnly = (settings.lockMode == .biometricOrPasscode)
            try? VaultKeyManager.shared.syncBiometricKeyStorage(masterKey: key, allowBiometricOnlyUnlock: allowBioOnly)
        }
    }

    // MARK: - Onboarding & Unlock / Lock Lifecycle

    func completeInitialSetup(passcode: String, lockMode: LockMode) throws {
        let allowBioOnly = (lockMode == .biometricOrPasscode)
        let key = try VaultKeyManager.shared.initializeVault(
            passcode: passcode,
            enableBiometricFastUnlock: allowBioOnly
        )
        settings.lockMode = lockMode
        saveSettings()

        try VaultDatabase.shared.openIfNeeded()
        // Create sensible default starter folders so the user sees immediate organization
        if (try? VaultDatabase.shared.fetchFolders(kind: .photo).isEmpty) == true {
            try? VaultDatabase.shared.createFolder(name: "صور خاصة", kind: .photo, iconName: "lock.fill", colorHex: "#3B82F6")
        }
        if (try? VaultDatabase.shared.fetchFolders(kind: .video).isEmpty) == true {
            try? VaultDatabase.shared.createFolder(name: "فيديوهات خاصة", kind: .video, iconName: "film.fill", colorHex: "#8B5CF6")
        }
        VaultDatabase.shared.syncShareFoldersManifest(enabled: settings.showFoldersInShareExtension)

        self.isInitialized = true
        self.masterKey = key
        self.isUnlocked = true
        self.showLockGateway = false
        refreshAllMetadata()
    }

    func unlockWithMasterKey(_ key: SymmetricKey) {
        self.masterKey = key
        self.isUnlocked = true
        self.showLockGateway = false
        self.backgroundTimestamp = nil

        try? VaultDatabase.shared.openIfNeeded()
        // Sync biometric storage with current policy
        let allowBioOnly = (settings.lockMode == .biometricOrPasscode)
        try? VaultKeyManager.shared.syncBiometricKeyStorage(masterKey: key, allowBiometricOnlyUnlock: allowBioOnly)

        // Ingest any photos/videos shared from the iOS Photos Share Sheet!
        Task {
            await ingestSharedInboxItemsIfNeeded()
            refreshAllMetadata()
        }
    }

    func lockVault(returnToDisguise: Bool = true) {
        masterKey = nil
        isUnlocked = false
        VaultThumbnailCache.shared.purgeAll()
        VaultConfiguration.purgeTemporaryFiles()
        if returnToDisguise {
            showLockGateway = settings.openDirectlyToLockScreen
        }
    }

    func openLockGateway() {
        guard isInitialized else { return }
        showLockGateway = true
    }

    func cancelLockGateway() {
        if !settings.openDirectlyToLockScreen {
            showLockGateway = false
        }
    }

    // MARK: - Scene Phase & Privacy Curtain

    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .inactive:
            if isUnlocked || showLockGateway {
                isPrivacyCurtainVisible = true
            }
        case .background:
            isPrivacyCurtainVisible = true
            if isUnlocked {
                if settings.autoLockTimeout == .immediate {
                    lockVault(returnToDisguise: true)
                } else {
                    backgroundTimestamp = Date()
                }
            }
        case .active:
            isPrivacyCurtainVisible = false
            if isUnlocked, let bgTime = backgroundTimestamp {
                let elapsed = Date().timeIntervalSince(bgTime)
                backgroundTimestamp = nil
                if elapsed >= Double(settings.autoLockTimeout.rawValue) {
                    lockVault(returnToDisguise: true)
                    return
                }
                // Check for newly shared items while app was open
                Task { await ingestSharedInboxItemsIfNeeded() }
            }
        @unknown default:
            break
        }
    }

    // MARK: - Share Extension Inbox Ingestion

    func ingestSharedInboxItemsIfNeeded() async {
        guard let key = masterKey else { return }
        let pending = VaultInboxService.pendingInboxCount()
        guard pending > 0 else { return }

        let ingested = await Task.detached(priority: .userInitiated) {
            (try? VaultInboxService.ingestPendingItems(masterKey: key)) ?? 0
        }.value

        if ingested > 0 {
            refreshAllMetadata()
            showToast("تمت إضافة \(ingested) عناصر واردة من معرض الصور إلى الخزنة بنجاح")
        }
    }

    // MARK: - Data Refresh & Folders

    func refreshAllMetadata() {
        photoFolders = (try? VaultDatabase.shared.fetchFolders(kind: .photo)) ?? []
        videoFolders = (try? VaultDatabase.shared.fetchFolders(kind: .video)) ?? []
        totalPhotoCount = (try? VaultDatabase.shared.countMediaItems(kind: .photo)) ?? 0
        totalVideoCount = (try? VaultDatabase.shared.countMediaItems(kind: .video)) ?? 0
        VaultDatabase.shared.syncShareFoldersManifest(enabled: settings.showFoldersInShareExtension)
        lastRefreshToken = UUID()
    }

    func createFolder(name: String, kind: MediaKind, iconName: String, colorHex: String) {
        do {
            _ = try VaultDatabase.shared.createFolder(name: name, kind: kind, iconName: iconName, colorHex: colorHex)
            refreshAllMetadata()
            showToast("تم إنشاء المجلد «\(name)»")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func renameFolder(_ folder: VaultFolder, newName: String, iconName: String, colorHex: String) {
        var updated = folder
        updated.name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.iconName = iconName
        updated.colorHex = colorHex
        do {
            try VaultDatabase.shared.updateFolder(updated)
            refreshAllMetadata()
            showToast("تم تحديث المجلد بنجاح")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func deleteFolder(_ folder: VaultFolder, deleteMediaInside: Bool) {
        do {
            if deleteMediaInside {
                let items = try VaultDatabase.shared.fetchMediaItems(kind: folder.kind, folderId: folder.id)
                try permanentlyDeleteItemsSync(items)
            }
            try VaultDatabase.shared.deleteFolder(id: folder.id)
            refreshAllMetadata()
            showToast(deleteMediaInside ? "تم حذف المجلد وجميع محتوياته نهائياً" : "تم حذف المجلد وبقيت الملفات في القائمة الرئيسية")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Media Import / Export / Move / Permanent Delete

    func importPickedFiles(_ files: [PickedMediaFile], intoFolderId folderId: String?) async {
        guard let key = masterKey, !files.isEmpty else { return }

        isBusy = true
        busyMessage = "جاري تشفير وحفظ الملفات بأمان..."
        busyProgress = 0

        let total = files.count
        var importedCount = 0

        for (index, picked) in files.enumerated() {
            do {
                let item: VaultMediaItem = try await Task.detached(priority: .userInitiated) {
                    defer { try? FileManager.default.removeItem(at: picked.tempURL) }
                    try VaultConfiguration.ensureDirectoriesExist()

                    let metadata: VaultMediaProcessor.MediaMetadata
                    switch picked.kind {
                    case .photo:
                        metadata = try VaultMediaProcessor.processPhoto(at: picked.tempURL)
                    case .video:
                        metadata = try await VaultMediaProcessor.processVideo(at: picked.tempURL)
                    }

                    let itemId = UUID().uuidString
                    let mediaFilename = "\(itemId).svf"
                    let thumbFilename = "\(itemId).svt"
                    let dstMedia = VaultConfiguration.mediaDirectoryURL.appendingPathComponent(mediaFilename)
                    let dstThumb = VaultConfiguration.thumbnailsDirectoryURL.appendingPathComponent(thumbFilename)

                    let fileKey = VaultKeyManager.shared.generateFileKey()
                    let encResult = try StreamingVaultCipher.encryptFile(
                        sourceURL: picked.tempURL,
                        destinationURL: dstMedia,
                        key: fileKey
                    )

                    let encThumb = try StreamingVaultCipher.encryptData(metadata.thumbnailJPEG, using: fileKey)
                    try encThumb.write(to: dstThumb, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])

                    let wrappedKey = try VaultKeyManager.shared.wrapFileKey(fileKey, with: key)
                    let newItem = VaultMediaItem(
                        id: itemId,
                        folderId: folderId,
                        kind: picked.kind,
                        originalFilename: picked.suggestedName,
                        fileExtension: metadata.fileExtension,
                        utTypeIdentifier: metadata.utTypeIdentifier,
                        encryptedFilename: mediaFilename,
                        thumbnailFilename: thumbFilename,
                        originalSize: encResult.originalSize,
                        width: metadata.width,
                        height: metadata.height,
                        duration: metadata.duration,
                        createdAt: Date(),
                        originalCreationDate: Date(),
                        wrappedItemKey: wrappedKey,
                        checksumSHA256: encResult.encryptedSHA256
                    )
                    try VaultDatabase.shared.insertMediaItem(newItem)
                    return newItem
                }.value

                _ = item
                importedCount += 1
                busyProgress = Double(index + 1) / Double(total)
            } catch {
                try? FileManager.default.removeItem(at: picked.tempURL)
            }
        }

        isBusy = false
        busyProgress = nil
        refreshAllMetadata()

        if importedCount > 0 {
            showToast("تم تشفير وحفظ \(importedCount) عناصر في الخزنة بنجاح")
        } else {
            showToast("تعذر استيراد الملفات المحددة", isError: true)
        }
    }

    /// Saves decrypted copies of selected items to the iPhone Photos Library while preserving originals inside the vault.
    func exportItemsToPhotoLibrary(_ items: [VaultMediaItem]) async {
        guard let key = masterKey, !items.isEmpty else { return }

        isBusy = true
        busyMessage = "جاري حفظ نسخة إلى معرض الصور..."
        busyProgress = 0

        var savedCount = 0
        var lastError: Error?

        for (idx, item) in items.enumerated() {
            do {
                try await PhotoLibraryService.saveCopyToPhotos(item: item, masterKey: key)
                savedCount += 1
            } catch {
                lastError = error
            }
            busyProgress = Double(idx + 1) / Double(items.count)
        }

        isBusy = false
        busyProgress = nil

        if savedCount == items.count {
            let msg = items.count == 1
                ? "تم حفظ نسخة في معرض الصور وبقي الأصل في الخزنة"
                : "تم حفظ \(savedCount) نسخ في معرض الصور وبقيت الأصول في الخزنة"
            showToast(msg)
        } else if savedCount > 0 {
            showToast("تم حفظ \(savedCount) من أصل \(items.count) في المعرض", isError: true)
        } else {
            showToast(lastError?.localizedDescription ?? "فشل الحفظ إلى معرض الصور", isError: true)
        }
    }

    func moveItems(_ items: [VaultMediaItem], toFolderId folderId: String?) {
        let ids = items.map(\.id)
        do {
            try VaultDatabase.shared.moveMediaItems(ids: ids, toFolderId: folderId)
            refreshAllMetadata()
            showToast(ids.count == 1 ? "تم نقل العنصر بنجاح" : "تم نقل \(ids.count) عناصر بنجاح")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func permanentlyDeleteItems(_ items: [VaultMediaItem]) {
        do {
            try permanentlyDeleteItemsSync(items)
            refreshAllMetadata()
            showToast(items.count == 1 ? "تم الحذف النهائي بنجاح" : "تم حذف \(items.count) عناصر نهائياً")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    private func permanentlyDeleteItemsSync(_ items: [VaultMediaItem]) throws {
        guard !items.isEmpty else { return }
        let fm = FileManager.default
        try VaultDatabase.shared.deleteMediaItems(ids: items.map(\.id))
        for item in items {
            VaultThumbnailCache.shared.remove(for: item.id)
            try? fm.removeItem(at: item.encryptedFileURL)
            try? fm.removeItem(at: item.thumbnailFileURL)
        }
    }

    // MARK: - Integrity Verification & Self-Healing

    func runIntegrityCheck() async -> VaultIntegrityReport {
        isBusy = true
        busyMessage = "جاري فحص سلامة جميع الملفات المشفرة..."
        busyProgress = 0

        let report = await Task.detached(priority: .userInitiated) { [weak self] in
            let dbHealthy = VaultDatabase.shared.isDatabaseHealthy()
            let allItems = (try? VaultDatabase.shared.fetchMediaItems(kind: nil, folderId: nil)) ?? []
            let fm = FileManager.default

            var verified = 0
            var missing = 0
            var corrupted = 0
            var totalBytes: Int64 = 0
            var knownMediaFiles = Set<String>()
            var knownThumbFiles = Set<String>()

            for (idx, item) in allItems.enumerated() {
                knownMediaFiles.insert(item.encryptedFilename)
                knownThumbFiles.insert(item.thumbnailFilename)

                if !fm.fileExists(atPath: item.encryptedFileURL.path) {
                    missing += 1
                } else {
                    if let attrs = try? fm.attributesOfItem(atPath: item.encryptedFileURL.path),
                       let size = (attrs[.size] as? NSNumber)?.int64Value {
                        totalBytes += size
                    }
                    if let sha = try? StreamingVaultCipher.sha256OfFile(at: item.encryptedFileURL),
                       sha == item.checksumSHA256 {
                        verified += 1
                    } else {
                        corrupted += 1
                    }
                }

                let p = Double(idx + 1) / Double(max(1, allItems.count))
                await MainActor.run { [weak self] in
                    self?.busyProgress = p
                }
            }

            // Clean up any orphaned files left behind by interrupted operations
            var orphanedCleaned = 0
            if let mediaFiles = try? fm.contentsOfDirectory(at: VaultConfiguration.mediaDirectoryURL, includingPropertiesForKeys: nil) {
                for url in mediaFiles where !knownMediaFiles.contains(url.lastPathComponent) {
                    try? fm.removeItem(at: url)
                    orphanedCleaned += 1
                }
            }
            if let thumbFiles = try? fm.contentsOfDirectory(at: VaultConfiguration.thumbnailsDirectoryURL, includingPropertiesForKeys: nil) {
                for url in thumbFiles where !knownThumbFiles.contains(url.lastPathComponent) {
                    try? fm.removeItem(at: url)
                    orphanedCleaned += 1
                }
            }

            return VaultIntegrityReport(
                totalItems: allItems.count,
                verifiedItems: verified,
                missingFilesCount: missing,
                corruptedFilesCount: corrupted,
                orphanedFilesCleaned: orphanedCleaned,
                totalEncryptedBytes: totalBytes,
                databaseHealthy: dbHealthy,
                checkedAt: Date()
            )
        }.value

        isBusy = false
        busyProgress = nil
        return report
    }

    // MARK: - Disguise App Icon Switcher

    func setDisguiseAppIcon(_ icon: DisguiseAppIcon) {
        guard UIApplication.shared.supportsAlternateIcons else {
            showToast("تغيير الأيقونة غير مدعوم على هذا الجهاز", isError: true)
            return
        }
        UIApplication.shared.setAlternateIconName(icon.alternateIconName) { [weak self] error in
            Task { @MainActor in
                if let error {
                    self?.showToast("تعذر تغيير الأيقونة: \(error.localizedDescription)", isError: true)
                } else {
                    self?.settings.selectedIcon = icon
                    self?.saveSettings()
                    self?.showToast("تم تغيير أيقونة التطبيق إلى «\(icon.arabicTitle)»")
                }
            }
        }
    }

    // MARK: - Toast Helper

    func showToast(_ message: String, isError: Bool = false) {
        toastDismissTask?.cancel()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            toastMessage = message
            toastIsError = isError
        }
        toastDismissTask = Task {
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self.toastMessage = nil
            }
        }
    }
}
