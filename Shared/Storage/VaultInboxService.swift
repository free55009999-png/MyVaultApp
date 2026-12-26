import Foundation
import CryptoKit

/// Handles write-only encrypted staging from Share Extension (using Curve25519 Public Key)
/// and ultra-fast ingestion into the main vault upon unlock (re-wrapping only the 32-byte key!).
enum VaultInboxService {
    enum InboxError: LocalizedError {
        case vaultNotInitializedYet
        case appGroupUnavailable

        var errorDescription: String? {
            switch self {
            case .vaultNotInitializedYet:
                return "يرجى فتح تطبيق «مفكرتي» وإعداد كلمة سر الخزنة مرة واحدة أولاً"
            case .appGroupUnavailable:
                return "مجلد المشاركة المشترك غير متاح حالياً"
            }
        }
    }

    // MARK: - Share Extension Side (Write-Only Encryption)

    static func loadAvailableFoldersManifest() -> [ShareFolderManifestItem] {
        guard let data = try? Data(contentsOf: VaultConfiguration.shareManifestURL),
              let manifest = try? JSONDecoder().decode(ShareFoldersManifest.self, from: data) else {
            return []
        }
        return manifest.folders
    }

    static func canAcceptSharedItems() -> Bool {
        FileManager.default.fileExists(atPath: VaultConfiguration.publicKeyURL.path)
    }

    /// Encrypts a photo or video directly from a temporary URL into the shared encrypted Inbox.
    /// Uses streaming chunk encryption (~2MB RAM) so large 4K videos never crash the Share Extension.
    static func stageSharedMedia(
        sourceURL: URL,
        kind: MediaKind,
        originalFilename: String,
        targetFolderId: String?,
        requestedNewFolderName: String?
    ) async throws {
        try VaultConfiguration.ensureDirectoriesExist()

        guard let publicKeyData = try? Data(contentsOf: VaultConfiguration.publicKeyURL),
              publicKeyData.count == 32 else {
            throw InboxError.vaultNotInitializedYet
        }

        let itemId = UUID().uuidString
        let mediaFilename = "\(itemId).svf"
        let thumbFilename = "\(itemId).svt"
        let entryFilename = "\(itemId).json"

        let inboxDir = VaultConfiguration.inboxDirectoryURL
        let destMediaURL = inboxDir.appendingPathComponent(mediaFilename)
        let destThumbURL = inboxDir.appendingPathComponent(thumbFilename)
        let destEntryURL = inboxDir.appendingPathComponent(entryFilename)

        let metadata: VaultMediaProcessor.MediaMetadata
        switch kind {
        case .photo:
            metadata = try VaultMediaProcessor.processPhoto(at: sourceURL)
        case .video:
            metadata = try await VaultMediaProcessor.processVideo(at: sourceURL)
        }

        // Generate a fresh 256-bit key for this item and encrypt both media & thumbnail
        let fileKey = SymmetricKey(size: .bits256)
        let encResult = try StreamingVaultCipher.encryptFile(
            sourceURL: sourceURL,
            destinationURL: destMediaURL,
            key: fileKey
        )

        let encryptedThumb = try StreamingVaultCipher.encryptData(metadata.thumbnailJPEG, using: fileKey)
        try encryptedThumb.write(to: destThumbURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])

        // Seal the 32-byte file key with the vault's Curve25519 PUBLIC key (Share Extension cannot decrypt it!)
        let sealedKey = try VaultKeyManager.sealFileKeyForInbox(
            fileKey: fileKey,
            recipientPublicKeyData: publicKeyData
        )

        let entry = PendingInboxEntry(
            id: itemId,
            kind: kind,
            targetFolderId: targetFolderId,
            requestedNewFolderName: requestedNewFolderName?.trimmingCharacters(in: .whitespacesAndNewlines),
            originalFilename: originalFilename.isEmpty ? "\(itemId).\(metadata.fileExtension)" : originalFilename,
            fileExtension: metadata.fileExtension,
            utTypeIdentifier: metadata.utTypeIdentifier,
            encryptedMediaFilename: mediaFilename,
            encryptedThumbnailFilename: thumbFilename,
            originalSize: encResult.originalSize,
            width: metadata.width,
            height: metadata.height,
            duration: metadata.duration,
            createdAt: Date(),
            sealedFileKey: sealedKey,
            encryptedChecksumSHA256: encResult.encryptedSHA256
        )

        let entryData = try JSONEncoder().encode(entry)
        try entryData.write(to: destEntryURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: - Main App Side (Fast Atomic Ingestion Upon Unlock)

    /// Moves all encrypted items from ShareInbox into the vault database and main folders.
    /// Does NOT re-encrypt large media files — only re-wraps their 32-byte keys with the Master Key!
    static func ingestPendingItems(masterKey: SymmetricKey) throws -> Int {
        try VaultConfiguration.ensureDirectoriesExist()
        let fm = FileManager.default
        let inboxDir = VaultConfiguration.inboxDirectoryURL

        guard let files = try? fm.contentsOfDirectory(at: inboxDir, includingPropertiesForKeys: [.creationDateKey]) else {
            return 0
        }

        let manifestFiles = files
            .filter { $0.pathExtension.lowercased() == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var ingestedCount = 0

        for manifestURL in manifestFiles {
            guard let data = try? Data(contentsOf: manifestURL),
                  let entry = try? JSONDecoder().decode(PendingInboxEntry.self, from: data) else {
                continue
            }

            let srcMedia = inboxDir.appendingPathComponent(entry.encryptedMediaFilename)
            let srcThumb = inboxDir.appendingPathComponent(entry.encryptedThumbnailFilename)

            guard fm.fileExists(atPath: srcMedia.path) else {
                try? fm.removeItem(at: manifestURL)
                try? fm.removeItem(at: srcThumb)
                continue
            }

            do {
                // Unseal the file key using the vault's private Curve25519 key, then re-wrap with Master Key
                let fileKey = try VaultKeyManager.shared.unsealInboxFileKey(
                    sealedPayload: entry.sealedFileKey,
                    masterKey: masterKey
                )
                let wrappedKey = try VaultKeyManager.shared.wrapFileKey(fileKey, with: masterKey)

                // Resolve destination folder (create if user typed a new folder name in Share Sheet)
                var resolvedFolderId = entry.targetFolderId
                if let newName = entry.requestedNewFolderName, !newName.isEmpty {
                    if let existing = try VaultDatabase.shared.findFolder(named: newName, kind: entry.kind) {
                        resolvedFolderId = existing.id
                    } else {
                        let created = try VaultDatabase.shared.createFolder(
                            name: newName,
                            kind: entry.kind,
                            iconName: entry.kind == .photo ? "photo.fill" : "film.fill",
                            colorHex: FolderPalette.colors.randomElement() ?? "#3B82F6"
                        )
                        resolvedFolderId = created.id
                    }
                } else if let candidateId = resolvedFolderId {
                    // Verify folder still exists
                    let folders = try VaultDatabase.shared.fetchFolders(kind: entry.kind)
                    if !folders.contains(where: { $0.id == candidateId }) {
                        resolvedFolderId = nil
                    }
                }

                let dstMedia = VaultConfiguration.mediaDirectoryURL.appendingPathComponent(entry.encryptedMediaFilename)
                let dstThumb = VaultConfiguration.thumbnailsDirectoryURL.appendingPathComponent(entry.encryptedThumbnailFilename)

                if fm.fileExists(atPath: dstMedia.path) {
                    try fm.removeItem(at: dstMedia)
                }
                try fm.moveItem(at: srcMedia, to: dstMedia)

                if fm.fileExists(atPath: srcThumb.path) {
                    if fm.fileExists(atPath: dstThumb.path) {
                        try fm.removeItem(at: dstThumb)
                    }
                    try fm.moveItem(at: srcThumb, to: dstThumb)
                }

                let mediaItem = VaultMediaItem(
                    id: entry.id,
                    folderId: resolvedFolderId,
                    kind: entry.kind,
                    originalFilename: entry.originalFilename,
                    fileExtension: entry.fileExtension,
                    utTypeIdentifier: entry.utTypeIdentifier,
                    encryptedFilename: entry.encryptedMediaFilename,
                    thumbnailFilename: entry.encryptedThumbnailFilename,
                    originalSize: entry.originalSize,
                    width: entry.width,
                    height: entry.height,
                    duration: entry.duration,
                    createdAt: entry.createdAt,
                    originalCreationDate: entry.createdAt,
                    wrappedItemKey: wrappedKey,
                    checksumSHA256: entry.encryptedChecksumSHA256
                )

                try VaultDatabase.shared.insertMediaItem(mediaItem)
                try? fm.removeItem(at: manifestURL)
                ingestedCount += 1
            } catch {
                // Keep entry intact if transient error occurred so no data is lost
                continue
            }
        }

        return ingestedCount
    }

    static func pendingInboxCount() -> Int {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: VaultConfiguration.inboxDirectoryURL,
            includingPropertiesForKeys: nil
        ) else {
            return 0
        }
        return files.filter { $0.pathExtension.lowercased() == "json" }.count
    }
}
