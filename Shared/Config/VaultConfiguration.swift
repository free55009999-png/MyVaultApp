import Foundation

/// Central configuration and secure file paths shared between the main app and Share Extension.
enum VaultConfiguration {
    /// Default fallback App Group identifier (can be overridden in Info.plist via `VaultAppGroupIdentifier`).
    static let defaultAppGroupIdentifier = "group.com.safevault.dailynotes"

    /// Keychain service identifier.
    static let keychainService = "com.safevault.dailynotes.keychain"

    /// Custom URL scheme used internally for encrypted AVAssetResourceLoader video streaming.
    static let streamingScheme = "svstream"

    /// Reads the configured App Group ID dynamically from Info.plist so sideloading / custom bundle IDs work cleanly.
    static var appGroupIdentifier: String {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "VaultAppGroupIdentifier") as? String,
           !configured.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !configured.contains("$(") {
            return configured
        }
        return defaultAppGroupIdentifier
    }

    /// Indicates whether the shared App Group container is actively available on this installation.
    static var isAppGroupAvailable: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) != nil
    }

    /// Root container for all vault files (uses App Group when available, otherwise Application Support).
    static var vaultRootURL: URL {
        if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            return groupURL.appendingPathComponent("VaultData", isDirectory: true)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return appSupport.appendingPathComponent("VaultData", isDirectory: true)
    }

    static var mediaDirectoryURL: URL {
        vaultRootURL.appendingPathComponent("Media", isDirectory: true)
    }

    static var thumbnailsDirectoryURL: URL {
        vaultRootURL.appendingPathComponent("Thumbnails", isDirectory: true)
    }

    static var inboxDirectoryURL: URL {
        vaultRootURL.appendingPathComponent("ShareInbox", isDirectory: true)
    }

    static var tempDirectoryURL: URL {
        vaultRootURL.appendingPathComponent("Temp", isDirectory: true)
    }

    static var databaseURL: URL {
        vaultRootURL.appendingPathComponent("vault.sqlite", isDirectory: false)
    }

    static var databaseBackupURL: URL {
        vaultRootURL.appendingPathComponent("vault.sqlite.bak", isDirectory: false)
    }

    static var publicKeyURL: URL {
        vaultRootURL.appendingPathComponent("share_public.key", isDirectory: false)
    }

    static var shareManifestURL: URL {
        vaultRootURL.appendingPathComponent("share_folders_manifest.json", isDirectory: false)
    }

    static var decoyNotesURL: URL {
        vaultRootURL.appendingPathComponent("decoy_notes.json", isDirectory: false)
    }

    static var settingsURL: URL {
        vaultRootURL.appendingPathComponent("vault_settings.json", isDirectory: false)
    }

    /// Ensures all required directories exist with strong file protection and backup exclusion where needed.
    static func ensureDirectoriesExist() throws {
        let fm = FileManager.default
        let directories = [
            vaultRootURL,
            mediaDirectoryURL,
            thumbnailsDirectoryURL,
            inboxDirectoryURL,
            tempDirectoryURL
        ]

        for dir in directories {
            if !fm.fileExists(atPath: dir.path) {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [
                    .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
                ])
            }
            var mutableURL = dir
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? mutableURL.setResourceValues(values)
        }
    }

    /// Securely clears any transient temporary files.
    static func purgeTemporaryFiles() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: tempDirectoryURL, includingPropertiesForKeys: nil) else {
            return
        }
        for item in items {
            try? fm.removeItem(at: item)
        }
    }
}
