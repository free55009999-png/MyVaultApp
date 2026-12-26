import Foundation
import SQLite3

/// Durable, dependency-free SQLite3 database layer with WAL journaling, FULL synchronous durability,
/// automatic rolling backup (`vault.sqlite.bak`), and self-healing integrity checks.
final class VaultDatabase {
    static let shared = VaultDatabase()

    private let queue = DispatchQueue(label: "com.safevault.dailynotes.sqlite", qos: .userInitiated)
    private var db: OpaquePointer?
    private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    enum DBError: LocalizedError {
        case openFailed(String)
        case executeFailed(String)
        case prepareFailed(String)

        var errorDescription: String? {
            switch self {
            case .openFailed(let m): return "تعذر فتح قاعدة بيانات الخزنة: \(m)"
            case .executeFailed(let m): return "خطأ في حفظ البيانات: \(m)"
            case .prepareFailed(let m): return "خطأ في الاستعلام: \(m)"
            }
        }
    }

    private init() {}

    // MARK: - Lifecycle

    func openIfNeeded() throws {
        try queue.sync {
            try openInternal()
        }
    }

    func close() {
        queue.sync {
            if let db {
                sqlite3_close_v2(db)
                self.db = nil
            }
        }
    }

    private func openInternal() throws {
        if db != nil { return }
        try VaultConfiguration.ensureDirectoriesExist()

        let dbPath = VaultConfiguration.databaseURL.path
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(dbPath, &handle, flags, nil) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown"
            if let handle { sqlite3_close(handle) }
            throw DBError.openFailed(msg)
        }

        self.db = handle
        sqlite3_busy_timeout(handle, 5000)

        // Verify integrity; if corrupted, attempt automatic restoration from vault.sqlite.bak
        if !runIntegrityCheckInternal() {
            sqlite3_close_v2(handle)
            self.db = nil
            try attemptRestoreFromBackup()
            var restoredHandle: OpaquePointer?
            guard sqlite3_open_v2(dbPath, &restoredHandle, flags, nil) == SQLITE_OK else {
                throw DBError.openFailed("فشل استعادة قاعدة البيانات")
            }
            self.db = restoredHandle
            sqlite3_busy_timeout(restoredHandle, 5000)
        }

        try execInternal("PRAGMA journal_mode = WAL;")
        try execInternal("PRAGMA synchronous = FULL;")
        try execInternal("PRAGMA foreign_keys = ON;")
        try createSchemaInternal()
    }

    private func createSchemaInternal() throws {
        let sql = """
        CREATE TABLE IF NOT EXISTS folders (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            kind TEXT NOT NULL,
            icon_name TEXT NOT NULL,
            color_hex TEXT NOT NULL,
            created_at REAL NOT NULL,
            sort_order INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE IF NOT EXISTS media_items (
            id TEXT PRIMARY KEY,
            folder_id TEXT,
            kind TEXT NOT NULL,
            original_filename TEXT NOT NULL,
            file_extension TEXT NOT NULL,
            ut_type TEXT NOT NULL,
            encrypted_filename TEXT NOT NULL,
            thumbnail_filename TEXT NOT NULL,
            original_size INTEGER NOT NULL,
            width INTEGER NOT NULL,
            height INTEGER NOT NULL,
            duration REAL NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            original_creation_date REAL,
            wrapped_key BLOB NOT NULL,
            checksum TEXT NOT NULL,
            FOREIGN KEY(folder_id) REFERENCES folders(id) ON DELETE SET NULL
        );

        CREATE INDEX IF NOT EXISTS idx_media_kind_folder_date
        ON media_items (kind, folder_id, created_at DESC);

        CREATE INDEX IF NOT EXISTS idx_folders_kind_order
        ON folders (kind, sort_order ASC, created_at ASC);
        """
        try execInternal(sql)
    }

    // MARK: - Folders CRUD

    func fetchFolders(kind: MediaKind? = nil) throws -> [VaultFolder] {
        try queue.sync {
            try openInternal()
            var sql = """
            SELECT f.id, f.name, f.kind, f.icon_name, f.color_hex, f.created_at, f.sort_order,
                   (SELECT COUNT(*) FROM media_items m WHERE m.folder_id = f.id AND m.kind = f.kind) AS cnt,
                   (SELECT m2.id FROM media_items m2 WHERE m2.folder_id = f.id AND m2.kind = f.kind ORDER BY m2.created_at DESC LIMIT 1) AS cover_id
            FROM folders f
            """
            if kind != nil {
                sql += " WHERE f.kind = ?"
            }
            sql += " ORDER BY f.sort_order ASC, f.created_at ASC;"

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DBError.prepareFailed(lastErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }

            if let kind {
                sqlite3_bind_text(stmt, 1, kind.rawValue, -1, SQLITE_TRANSIENT)
            }

            var folders: [VaultFolder] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = columnText(stmt, 0)
                let name = columnText(stmt, 1)
                let kindRaw = columnText(stmt, 2)
                let iconName = columnText(stmt, 3)
                let colorHex = columnText(stmt, 4)
                let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
                let sortOrder = Int(sqlite3_column_int(stmt, 6))
                let count = Int(sqlite3_column_int(stmt, 7))
                let coverId = columnOptionalText(stmt, 8)

                var folder = VaultFolder(
                    id: id,
                    name: name,
                    kind: MediaKind(rawValue: kindRaw) ?? .photo,
                    iconName: iconName,
                    colorHex: colorHex,
                    createdAt: createdAt,
                    sortOrder: sortOrder
                )
                folder.itemCount = count
                folder.coverItemId = coverId
                folders.append(folder)
            }
            return folders
        }
    }

    @discardableResult
    func createFolder(name: String, kind: MediaKind, iconName: String = "folder.fill", colorHex: String = "#3B82F6") throws -> VaultFolder {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = VaultFolder(
            id: UUID().uuidString,
            name: trimmed.isEmpty ? "مجلد جديد" : trimmed,
            kind: kind,
            iconName: iconName,
            colorHex: colorHex,
            createdAt: Date(),
            sortOrder: Int(Date().timeIntervalSince1970)
        )
        try queue.sync {
            try openInternal()
            let sql = """
            INSERT INTO folders (id, name, kind, icon_name, color_hex, created_at, sort_order)
            VALUES (?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DBError.prepareFailed(lastErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, folder.id, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, folder.name, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 3, folder.kind.rawValue, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 4, folder.iconName, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 5, folder.colorHex, -1, SQLITE_TRANSIENT)
            sqlite3_bind_double(stmt, 6, folder.createdAt.timeIntervalSince1970)
            sqlite3_bind_int(stmt, 7, Int32(folder.sortOrder))

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DBError.executeFailed(lastErrorMessage())
            }
            createRollingBackupInternal()
        }
        return folder
    }

    func updateFolder(_ folder: VaultFolder) throws {
        try queue.sync {
            try openInternal()
            let sql = "UPDATE folders SET name = ?, icon_name = ?, color_hex = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DBError.prepareFailed(lastErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, folder.name, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, folder.iconName, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 3, folder.colorHex, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 4, folder.id, -1, SQLITE_TRANSIENT)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DBError.executeFailed(lastErrorMessage())
            }
            createRollingBackupInternal()
        }
    }

    /// Deletes a folder. If `deleteItemsInside` is false, items are safely moved to "All" (`folder_id = NULL`).
    func deleteFolder(id: String) throws {
        try queue.sync {
            try openInternal()
            let sql = "DELETE FROM folders WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DBError.prepareFailed(lastErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DBError.executeFailed(lastErrorMessage())
            }
            createRollingBackupInternal()
        }
    }

    func findFolder(named name: String, kind: MediaKind) throws -> VaultFolder? {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = try fetchFolders(kind: kind)
        return existing.first { $0.name.caseInsensitiveCompare(normalized) == .orderedSame }
    }

    // MARK: - Media Items CRUD

    func insertMediaItem(_ item: VaultMediaItem) throws {
        try queue.sync {
            try openInternal()
            let sql = """
            INSERT OR REPLACE INTO media_items (
                id, folder_id, kind, original_filename, file_extension, ut_type,
                encrypted_filename, thumbnail_filename, original_size, width, height,
                duration, created_at, original_creation_date, wrapped_key, checksum
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DBError.prepareFailed(lastErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, item.id, -1, SQLITE_TRANSIENT)
            if let folderId = item.folderId {
                sqlite3_bind_text(stmt, 2, folderId, -1, SQLITE_TRANSIENT)
            } else {
                sqlite3_bind_null(stmt, 2)
            }
            sqlite3_bind_text(stmt, 3, item.kind.rawValue, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 4, item.originalFilename, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 5, item.fileExtension, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 6, item.utTypeIdentifier, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 7, item.encryptedFilename, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 8, item.thumbnailFilename, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int64(stmt, 9, item.originalSize)
            sqlite3_bind_int(stmt, 10, Int32(item.width))
            sqlite3_bind_int(stmt, 11, Int32(item.height))
            sqlite3_bind_double(stmt, 12, item.duration)
            sqlite3_bind_double(stmt, 13, item.createdAt.timeIntervalSince1970)
            if let origDate = item.originalCreationDate {
                sqlite3_bind_double(stmt, 14, origDate.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 14)
            }
            item.wrappedItemKey.withUnsafeBytes { rawBuf in
                sqlite3_bind_blob(stmt, 15, rawBuf.baseAddress, Int32(item.wrappedItemKey.count), SQLITE_TRANSIENT)
            }
            sqlite3_bind_text(stmt, 16, item.checksumSHA256, -1, SQLITE_TRANSIENT)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DBError.executeFailed(lastErrorMessage())
            }
            createRollingBackupInternal()
        }
    }

    /// Fetches media items filtered by kind and optional folder (`folderId == nil` fetches ALL items of that kind).
    func fetchMediaItems(
        kind: MediaKind? = nil,
        folderId: String? = nil,
        onlyUncategorized: Bool = false,
        sortOrder: MediaSortOrder = .newestFirst
    ) throws -> [VaultMediaItem] {
        try queue.sync {
            try openInternal()
            var conditions: [String] = []
            if kind != nil { conditions.append("kind = ?") }
            if onlyUncategorized {
                conditions.append("folder_id IS NULL")
            } else if folderId != nil {
                conditions.append("folder_id = ?")
            }

            var sql = """
            SELECT id, folder_id, kind, original_filename, file_extension, ut_type,
                   encrypted_filename, thumbnail_filename, original_size, width, height,
                   duration, created_at, original_creation_date, wrapped_key, checksum
            FROM media_items
            """
            if !conditions.isEmpty {
                sql += " WHERE " + conditions.joined(separator: " AND ")
            }

            switch sortOrder {
            case .newestFirst:
                sql += " ORDER BY created_at DESC;"
            case .oldestFirst:
                sql += " ORDER BY created_at ASC;"
            case .largestFirst:
                sql += " ORDER BY original_size DESC, created_at DESC;"
            }

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DBError.prepareFailed(lastErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }

            var bindIdx: Int32 = 1
            if let kind {
                sqlite3_bind_text(stmt, bindIdx, kind.rawValue, -1, SQLITE_TRANSIENT)
                bindIdx += 1
            }
            if !onlyUncategorized, let folderId {
                sqlite3_bind_text(stmt, bindIdx, folderId, -1, SQLITE_TRANSIENT)
            }

            var items: [VaultMediaItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                items.append(parseMediaItemRow(stmt))
            }
            return items
        }
    }

    func fetchMediaItem(id: String) throws -> VaultMediaItem? {
        try queue.sync {
            try openInternal()
            let sql = """
            SELECT id, folder_id, kind, original_filename, file_extension, ut_type,
                   encrypted_filename, thumbnail_filename, original_size, width, height,
                   duration, created_at, original_creation_date, wrapped_key, checksum
            FROM media_items WHERE id = ? LIMIT 1;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DBError.prepareFailed(lastErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT)
            if sqlite3_step(stmt) == SQLITE_ROW {
                return parseMediaItemRow(stmt)
            }
            return nil
        }
    }

    func moveMediaItems(ids: [String], toFolderId folderId: String?) throws {
        guard !ids.isEmpty else { return }
        try queue.sync {
            try openInternal()
            try execInternal("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let sql = "UPDATE media_items SET folder_id = ? WHERE id = ?;"
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                    throw DBError.prepareFailed(lastErrorMessage())
                }
                defer { sqlite3_finalize(stmt) }

                for itemId in ids {
                    sqlite3_reset(stmt)
                    if let folderId {
                        sqlite3_bind_text(stmt, 1, folderId, -1, SQLITE_TRANSIENT)
                    } else {
                        sqlite3_bind_null(stmt, 1)
                    }
                    sqlite3_bind_text(stmt, 2, itemId, -1, SQLITE_TRANSIENT)
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw DBError.executeFailed(lastErrorMessage())
                    }
                }
                try execInternal("COMMIT;")
                createRollingBackupInternal()
            } catch {
                try? execInternal("ROLLBACK;")
                throw error
            }
        }
    }

    func deleteMediaItems(ids: [String]) throws {
        guard !ids.isEmpty else { return }
        try queue.sync {
            try openInternal()
            try execInternal("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let sql = "DELETE FROM media_items WHERE id = ?;"
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                    throw DBError.prepareFailed(lastErrorMessage())
                }
                defer { sqlite3_finalize(stmt) }

                for itemId in ids {
                    sqlite3_reset(stmt)
                    sqlite3_bind_text(stmt, 1, itemId, -1, SQLITE_TRANSIENT)
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw DBError.executeFailed(lastErrorMessage())
                    }
                }
                try execInternal("COMMIT;")
                createRollingBackupInternal()
            } catch {
                try? execInternal("ROLLBACK;")
                throw error
            }
        }
    }

    func countMediaItems(kind: MediaKind) throws -> Int {
        try queue.sync {
            try openInternal()
            let sql = "SELECT COUNT(*) FROM media_items WHERE kind = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DBError.prepareFailed(lastErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, kind.rawValue, -1, SQLITE_TRANSIENT)
            if sqlite3_step(stmt) == SQLITE_ROW {
                return Int(sqlite3_column_int(stmt, 0))
            }
            return 0
        }
    }

    // MARK: - Share Extension Folder Manifest Sync

    func syncShareFoldersManifest(enabled: Bool) {
        let fm = FileManager.default
        if !enabled {
            try? fm.removeItem(at: VaultConfiguration.shareManifestURL)
            return
        }
        guard let allFolders = try? fetchFolders(kind: nil) else { return }
        let items = allFolders.map {
            ShareFolderManifestItem(
                id: $0.id,
                name: $0.name,
                kind: $0.kind,
                iconName: $0.iconName,
                colorHex: $0.colorHex
            )
        }
        let manifest = ShareFoldersManifest(updatedAt: Date(), folders: items)
        if let data = try? JSONEncoder().encode(manifest) {
            try? data.write(to: VaultConfiguration.shareManifestURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    // MARK: - Integrity & Rolling Backup

    func isDatabaseHealthy() -> Bool {
        queue.sync {
            guard (try? openInternal()) != nil else { return false }
            return runIntegrityCheckInternal()
        }
    }

    private func runIntegrityCheckInternal() -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA integrity_check;", -1, &stmt, nil) == SQLITE_OK else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return columnText(stmt, 0).lowercased() == "ok"
        }
        return false
    }

    private func createRollingBackupInternal() {
        guard let srcDb = db else { return }
        let backupPath = VaultConfiguration.databaseBackupURL.path
        var dstDb: OpaquePointer?
        guard sqlite3_open_v2(backupPath, &dstDb, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let dstDb else {
            return
        }
        defer { sqlite3_close_v2(dstDb) }

        if let backup = sqlite3_backup_init(dstDb, "main", srcDb, "main") {
            sqlite3_backup_step(backup, -1)
            sqlite3_backup_finish(backup)
        }
    }

    private func attemptRestoreFromBackup() throws {
        let fm = FileManager.default
        let backupURL = VaultConfiguration.databaseBackupURL
        let dbURL = VaultConfiguration.databaseURL
        guard fm.fileExists(atPath: backupURL.path) else { return }
        // Remove WAL/SHM sidecars of corrupted db
        try? fm.removeItem(atPath: dbURL.path + "-wal")
        try? fm.removeItem(atPath: dbURL.path + "-shm")
        if fm.fileExists(atPath: dbURL.path) {
            try? fm.removeItem(at: dbURL)
        }
        try fm.copyItem(at: backupURL, to: dbURL)
    }

    // MARK: - Row Parsing & Helpers

    private func parseMediaItemRow(_ stmt: OpaquePointer?) -> VaultMediaItem {
        let id = columnText(stmt, 0)
        let folderId = columnOptionalText(stmt, 1)
        let kind = MediaKind(rawValue: columnText(stmt, 2)) ?? .photo
        let originalFilename = columnText(stmt, 3)
        let fileExtension = columnText(stmt, 4)
        let utType = columnText(stmt, 5)
        let encryptedFilename = columnText(stmt, 6)
        let thumbnailFilename = columnText(stmt, 7)
        let originalSize = sqlite3_column_int64(stmt, 8)
        let width = Int(sqlite3_column_int(stmt, 9))
        let height = Int(sqlite3_column_int(stmt, 10))
        let duration = sqlite3_column_double(stmt, 11)
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 12))
        let origDate: Date? = sqlite3_column_type(stmt, 13) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 13))
        let wrappedKey = columnBlob(stmt, 14)
        let checksum = columnText(stmt, 15)

        return VaultMediaItem(
            id: id,
            folderId: folderId,
            kind: kind,
            originalFilename: originalFilename,
            fileExtension: fileExtension,
            utTypeIdentifier: utType,
            encryptedFilename: encryptedFilename,
            thumbnailFilename: thumbnailFilename,
            originalSize: originalSize,
            width: width,
            height: height,
            duration: duration,
            createdAt: createdAt,
            originalCreationDate: origDate,
            wrappedItemKey: wrappedKey,
            checksumSHA256: checksum
        )
    }

    private func execInternal(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? lastErrorMessage()
            sqlite3_free(errMsg)
            throw DBError.executeFailed(msg)
        }
    }

    private func lastErrorMessage() -> String {
        guard let db else { return "Database closed" }
        return String(cString: sqlite3_errmsg(db))
    }

    private func columnText(_ stmt: OpaquePointer?, _ idx: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: cStr)
    }

    private func columnOptionalText(_ stmt: OpaquePointer?, _ idx: Int32) -> String? {
        guard sqlite3_column_type(stmt, idx) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, idx) else {
            return nil
        }
        return String(cString: cStr)
    }

    private func columnBlob(_ stmt: OpaquePointer?, _ idx: Int32) -> Data {
        guard let ptr = sqlite3_column_blob(stmt, idx) else { return Data() }
        let len = Int(sqlite3_column_bytes(stmt, idx))
        return Data(bytes: ptr, count: len)
    }
}
