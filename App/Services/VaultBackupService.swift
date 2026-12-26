import Foundation
import CryptoKit

/// Single-file encrypted vault backup container (`.svbackup`) using streaming IO.
/// Format:
///   [0..4]   Magic "SVB1"
///   [4..36]  32-byte PBKDF2 salt
///   [36..40] Manifest JSON encrypted length (UInt32 BE)
///   [40..]   Encrypted manifest JSON (contains folders, item metadata, and wrapped file keys under backupKey)
///   Then sequential records for each item:
///     - [8 bytes UInt64 BE]: encrypted media file byte length
///     - [N bytes]: raw encrypted media file (`.svf`, already AES-256-GCM authenticated!)
///     - [4 bytes UInt32 BE]: encrypted thumbnail byte length
///     - [M bytes]: raw encrypted thumbnail (`.svt`)
/// Notice: Because media files are already encrypted with per-file 256-bit keys, backup & restore run at near raw disk speed!
enum VaultBackupService {
    private static let magic: [UInt8] = [0x53, 0x56, 0x42, 0x31] // "SVB1"

    struct BackupManifest: Codable {
        let version: Int
        let createdAt: Date
        let folders: [VaultFolder]
        let items: [BackupItemEntry]
    }

    struct BackupItemEntry: Codable {
        let item: VaultMediaItem // wrappedItemKey re-wrapped with backupKey!
    }

    struct RestoreSummary {
        let foldersRestored: Int
        let itemsRestored: Int
        let skippedDuplicates: Int
    }

    enum BackupError: LocalizedError {
        case invalidFileFormat
        case wrongPasswordOrCorrupted
        case truncatedBackup

        var errorDescription: String? {
            switch self {
            case .invalidFileFormat: return "ملف النسخة الاحتياطية غير صالح"
            case .wrongPasswordOrCorrupted: return "كلمة سر النسخة الاحتياطية غير صحيحة أو الملف تالف"
            case .truncatedBackup: return "ملف النسخة الاحتياطية غير مكتمل"
            }
        }
    }

    // MARK: - Export Encrypted Single-File Backup

    static func createEncryptedBackup(
        masterKey: SymmetricKey,
        backupPassword: String,
        progress: @escaping @Sendable (Double) -> Void
    ) throws -> URL {
        try VaultConfiguration.ensureDirectoriesExist()

        let folders = try VaultDatabase.shared.fetchFolders(kind: nil)
        let allItems = try VaultDatabase.shared.fetchMediaItems(kind: nil, folderId: nil, sortOrder: .oldestFirst)

        let salt = try VaultKeyManager.shared.randomBytes(count: 32)
        let backupKey = try VaultKeyManager.shared.deriveBackupKey(password: backupPassword, salt: salt)

        // Re-wrap every item's unique 256-bit file key under backupKey
        var backupEntries: [BackupItemEntry] = []
        var validItems: [VaultMediaItem] = []
        let fm = FileManager.default

        for item in allItems {
            guard fm.fileExists(atPath: item.encryptedFileURL.path) else { continue }
            let fileKey = try VaultKeyManager.shared.unwrapFileKey(item.wrappedItemKey, with: masterKey)
            let wrappedForBackup = try VaultKeyManager.shared.wrapFileKey(fileKey, with: backupKey)
            let copyItem = VaultMediaItem(
                id: item.id,
                folderId: item.folderId,
                kind: item.kind,
                originalFilename: item.originalFilename,
                fileExtension: item.fileExtension,
                utTypeIdentifier: item.utTypeIdentifier,
                encryptedFilename: item.encryptedFilename,
                thumbnailFilename: item.thumbnailFilename,
                originalSize: item.originalSize,
                width: item.width,
                height: item.height,
                duration: item.duration,
                createdAt: item.createdAt,
                originalCreationDate: item.originalCreationDate,
                wrappedItemKey: wrappedForBackup,
                checksumSHA256: item.checksumSHA256
            )
            backupEntries.append(BackupItemEntry(item: copyItem))
            validItems.append(copyItem)
        }

        let manifest = BackupManifest(version: 1, createdAt: Date(), folders: folders, items: backupEntries)
        let manifestJSON = try JSONEncoder().encode(manifest)
        let encryptedManifest = try StreamingVaultCipher.encryptData(manifestJSON, using: backupKey)

        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "yyyy-MM-dd_HH-mm"
        let outURL = VaultConfiguration.tempDirectoryURL
            .appendingPathComponent("MyNotes_Backup_\(dateFmt.string(from: Date())).svbackup")

        if fm.fileExists(atPath: outURL.path) {
            try fm.removeItem(at: outURL)
        }
        fm.createFile(atPath: outURL.path, contents: nil)

        let outHandle = try FileHandle(forWritingTo: outURL)
        defer { try? outHandle.close() }

        try outHandle.write(contentsOf: Data(magic))
        try outHandle.write(contentsOf: salt)
        try outHandle.write(contentsOf: UInt32(encryptedManifest.count).bigEndianData)
        try outHandle.write(contentsOf: encryptedManifest)

        let total = max(1, validItems.count)
        for (idx, item) in validItems.enumerated() {
            try autoreleasepool {
                let mediaURL = item.encryptedFileURL
                let mediaAttrs = try fm.attributesOfItem(atPath: mediaURL.path)
                let mediaSize = (mediaAttrs[.size] as? NSNumber)?.uint64Value ?? 0

                try outHandle.write(contentsOf: mediaSize.bigEndianData)
                try streamCopy(from: mediaURL, to: outHandle)

                let thumbData = (try? Data(contentsOf: item.thumbnailFileURL)) ?? Data()
                try outHandle.write(contentsOf: UInt32(thumbData.count).bigEndianData)
                if !thumbData.isEmpty {
                    try outHandle.write(contentsOf: thumbData)
                }
            }
            progress(Double(idx + 1) / Double(total))
        }

        try outHandle.synchronize()
        return outURL
    }

    // MARK: - Restore Encrypted Single-File Backup

    static func restoreEncryptedBackup(
        from backupURL: URL,
        backupPassword: String,
        masterKey: SymmetricKey,
        progress: @escaping @Sendable (Double) -> Void
    ) throws -> RestoreSummary {
        try VaultConfiguration.ensureDirectoriesExist()
        let fm = FileManager.default

        let inHandle = try FileHandle(forReadingFrom: backupURL)
        defer { try? inHandle.close() }

        guard let magicData = try inHandle.read(upToCount: 4),
              Array(magicData) == magic else {
            throw BackupError.invalidFileFormat
        }
        guard let salt = try inHandle.read(upToCount: 32), salt.count == 32,
              let manifestLenData = try inHandle.read(upToCount: 4), manifestLenData.count == 4 else {
            throw BackupError.truncatedBackup
        }

        let manifestLen = Int(manifestLenData.uint32BE)
        guard let encManifest = try inHandle.read(upToCount: manifestLen), encManifest.count == manifestLen else {
            throw BackupError.truncatedBackup
        }

        let backupKey = try VaultKeyManager.shared.deriveBackupKey(password: backupPassword, salt: salt)
        let manifestData: Data
        do {
            manifestData = try StreamingVaultCipher.decryptData(encManifest, using: backupKey)
        } catch {
            throw BackupError.wrongPasswordOrCorrupted
        }

        let manifest = try JSONDecoder().decode(BackupManifest.self, from: manifestData)

        // Restore folders (preserving existing folders without duplication)
        var folderIdMap: [String: String] = [:]
        var restoredFolders = 0
        for folder in manifest.folders {
            if let existing = try VaultDatabase.shared.findFolder(named: folder.name, kind: folder.kind) {
                folderIdMap[folder.id] = existing.id
            } else {
                let created = try VaultDatabase.shared.createFolder(
                    name: folder.name,
                    kind: folder.kind,
                    iconName: folder.iconName,
                    colorHex: folder.colorHex
                )
                folderIdMap[folder.id] = created.id
                restoredFolders += 1
            }
        }

        var restoredItems = 0
        var skippedDuplicates = 0
        let total = max(1, manifest.items.count)

        for (idx, entry) in manifest.items.enumerated() {
            try autoreleasepool {
                guard let mediaSizeData = try inHandle.read(upToCount: 8), mediaSizeData.count == 8 else {
                    throw BackupError.truncatedBackup
                }
                let mediaSize = mediaSizeData.uint64BE

                let alreadyExists = (try? VaultDatabase.shared.fetchMediaItem(id: entry.item.id)) != nil

                if alreadyExists {
                    // Skip media bytes cleanly
                    let currentPos = try inHandle.offset()
                    try inHandle.seek(toOffset: currentPos + mediaSize)
                    guard let thumbLenData = try inHandle.read(upToCount: 4), thumbLenData.count == 4 else {
                        throw BackupError.truncatedBackup
                    }
                    let thumbLen = UInt64(thumbLenData.uint32BE)
                    let thumbPos = try inHandle.offset()
                    try inHandle.seek(toOffset: thumbPos + thumbLen)
                    skippedDuplicates += 1
                } else {
                    let dstMedia = VaultConfiguration.mediaDirectoryURL.appendingPathComponent(entry.item.encryptedFilename)
                    try streamExtract(from: inHandle, byteCount: mediaSize, to: dstMedia)

                    guard let thumbLenData = try inHandle.read(upToCount: 4), thumbLenData.count == 4 else {
                        throw BackupError.truncatedBackup
                    }
                    let thumbLen = Int(thumbLenData.uint32BE)
                    if thumbLen > 0 {
                        guard let thumbData = try inHandle.read(upToCount: thumbLen), thumbData.count == thumbLen else {
                            throw BackupError.truncatedBackup
                        }
                        let dstThumb = VaultConfiguration.thumbnailsDirectoryURL.appendingPathComponent(entry.item.thumbnailFilename)
                        try thumbData.write(to: dstThumb, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    }

                    // Re-wrap file key with the current vault's Master Key
                    let fileKey = try VaultKeyManager.shared.unwrapFileKey(entry.item.wrappedItemKey, with: backupKey)
                    let newWrappedKey = try VaultKeyManager.shared.wrapFileKey(fileKey, with: masterKey)
                    let mappedFolderId = entry.item.folderId.flatMap { folderIdMap[$0] }

                    let restoredItem = VaultMediaItem(
                        id: entry.item.id,
                        folderId: mappedFolderId,
                        kind: entry.item.kind,
                        originalFilename: entry.item.originalFilename,
                        fileExtension: entry.item.fileExtension,
                        utTypeIdentifier: entry.item.utTypeIdentifier,
                        encryptedFilename: entry.item.encryptedFilename,
                        thumbnailFilename: entry.item.thumbnailFilename,
                        originalSize: entry.item.originalSize,
                        width: entry.item.width,
                        height: entry.item.height,
                        duration: entry.item.duration,
                        createdAt: entry.item.createdAt,
                        originalCreationDate: entry.item.originalCreationDate,
                        wrappedItemKey: newWrappedKey,
                        checksumSHA256: entry.item.checksumSHA256
                    )

                    try VaultDatabase.shared.insertMediaItem(restoredItem)
                    restoredItems += 1
                }
            }
            progress(Double(idx + 1) / Double(total))
        }

        _ = fm
        return RestoreSummary(
            foldersRestored: restoredFolders,
            itemsRestored: restoredItems,
            skippedDuplicates: skippedDuplicates
        )
    }

    // MARK: - Streaming IO Helpers

    private static func streamCopy(from sourceURL: URL, to outHandle: FileHandle) throws {
        let inHandle = try FileHandle(forReadingFrom: sourceURL)
        defer { try? inHandle.close() }
        while true {
            let chunk = try autoreleasepool { try inHandle.read(upToCount: 1_048_576) }
            guard let chunk, !chunk.isEmpty else { break }
            try outHandle.write(contentsOf: chunk)
        }
    }

    private static func streamExtract(from inHandle: FileHandle, byteCount: UInt64, to destURL: URL) throws {
        let fm = FileManager.default
        let tempURL = destURL.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).svrestore")
        fm.createFile(atPath: tempURL.path, contents: nil, attributes: [
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
        ])
        defer {
            if fm.fileExists(atPath: tempURL.path) {
                try? fm.removeItem(at: tempURL)
            }
        }

        let outHandle = try FileHandle(forWritingTo: tempURL)
        var didClose = false
        defer { if !didClose { try? outHandle.close() } }

        var remaining = byteCount
        while remaining > 0 {
            let toRead = Int(min(1_048_576, remaining))
            guard let chunk = try inHandle.read(upToCount: toRead), chunk.count == toRead else {
                throw BackupError.truncatedBackup
            }
            try outHandle.write(contentsOf: chunk)
            remaining -= UInt64(chunk.count)
        }

        try outHandle.synchronize()
        try outHandle.close()
        didClose = true

        if fm.fileExists(atPath: destURL.path) {
            _ = try fm.replaceItemAt(destURL, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: destURL)
        }
    }
}

private extension UInt32 {
    var bigEndianData: Data {
        var v = bigEndian
        return Data(bytes: &v, count: 4)
    }
}

private extension UInt64 {
    var bigEndianData: Data {
        var v = bigEndian
        return Data(bytes: &v, count: 8)
    }
}

private extension Data {
    var uint32BE: UInt32 {
        var v: UInt32 = 0
        for i in 0..<4 { v = (v << 8) | UInt32(self[startIndex + i]) }
        return v
    }

    var uint64BE: UInt64 {
        var v: UInt64 = 0
        for i in 0..<8 { v = (v << 8) | UInt64(self[startIndex + i]) }
        return v
    }
}
