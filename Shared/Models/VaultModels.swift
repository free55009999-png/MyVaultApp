import Foundation
import SwiftUI

// MARK: - Media Kind

enum MediaKind: String, Codable, CaseIterable, Identifiable {
    case photo
    case video

    var id: String { rawValue }

    var arabicTitle: String {
        switch self {
        case .photo: return "الصور"
        case .video: return "الفيديو"
        }
    }

    var singularArabic: String {
        switch self {
        case .photo: return "صورة"
        case .video: return "فيديو"
        }
    }

    var systemIcon: String {
        switch self {
        case .photo: return "photo.on.rectangle.angled"
        case .video: return "play.rectangle.on.rectangle"
        }
    }
}

// MARK: - Folder Model

struct VaultFolder: Identifiable, Hashable, Codable {
    let id: String
    var name: String
    var kind: MediaKind
    var iconName: String
    var colorHex: String
    var createdAt: Date
    var sortOrder: Int

    // Computed / hydrated UI metadata
    var itemCount: Int = 0
    var coverItemId: String?

    enum CodingKeys: String, CodingKey {
        case id, name, kind, iconName, colorHex, createdAt, sortOrder
    }

    var swiftUIColor: Color {
        Color(hex: colorHex) ?? .blue
    }
}

// MARK: - Encrypted Media Item Model

struct VaultMediaItem: Identifiable, Hashable, Codable {
    let id: String
    var folderId: String?
    let kind: MediaKind
    let originalFilename: String
    let fileExtension: String
    let utTypeIdentifier: String
    let encryptedFilename: String
    let thumbnailFilename: String
    let originalSize: Int64
    let width: Int
    let height: Int
    let duration: Double
    let createdAt: Date
    let originalCreationDate: Date?
    let wrappedItemKey: Data
    let checksumSHA256: String

    var encryptedFileURL: URL {
        VaultConfiguration.mediaDirectoryURL.appendingPathComponent(encryptedFilename)
    }

    var thumbnailFileURL: URL {
        VaultConfiguration.thumbnailsDirectoryURL.appendingPathComponent(thumbnailFilename)
    }

    var formattedDuration: String {
        guard duration > 0 else { return "" }
        let totalSeconds = Int(duration.rounded())
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: originalSize, countStyle: .file)
    }

    var formattedDimensions: String {
        guard width > 0 && height > 0 else { return "—" }
        return "\(width) × \(height)"
    }
}

// MARK: - Sorting & Display Density

enum MediaSortOrder: String, CaseIterable, Identifiable, Codable {
    case newestFirst
    case oldestFirst
    case largestFirst

    var id: String { rawValue }

    var arabicTitle: String {
        switch self {
        case .newestFirst: return "الأحدث أولاً"
        case .oldestFirst: return "الأقدم أولاً"
        case .largestFirst: return "الأكبر حجماً"
        }
    }

    var systemIcon: String {
        switch self {
        case .newestFirst: return "arrow.down.circle"
        case .oldestFirst: return "arrow.up.circle"
        case .largestFirst: return "externaldrive"
        }
    }
}

/// Controls visible items per screen (e.g., ~6, ~12, ~24, or compact ~35).
enum GridDensityOption: Int, CaseIterable, Identifiable, Codable {
    case perPage6 = 6
    case perPage12 = 12
    case perPage24 = 24
    case perPage35 = 35

    var id: Int { rawValue }

    var columnsCount: Int {
        switch self {
        case .perPage6: return 2
        case .perPage12: return 3
        case .perPage24: return 4
        case .perPage35: return 5
        }
    }

    var targetRowsPerScreen: CGFloat {
        switch self {
        case .perPage6: return 3.0
        case .perPage12: return 4.0
        case .perPage24: return 6.0
        case .perPage35: return 7.0
        }
    }

    var arabicTitle: String {
        switch self {
        case .perPage6: return "6 عناصر في الصفحة"
        case .perPage12: return "12 عنصراً في الصفحة"
        case .perPage24: return "24 عنصراً في الصفحة"
        case .perPage35: return "عرض مكثف (35)"
        }
    }

    var shortLabel: String {
        switch self {
        case .perPage6: return "6"
        case .perPage12: return "12"
        case .perPage24: return "24"
        case .perPage35: return "35"
        }
    }

    /// Computes tile height dynamically so the screen displays approximately the requested count.
    func tileHeight(containerWidth: CGFloat, containerHeight: CGFloat, spacing: CGFloat = 4) -> CGFloat {
        let cols = CGFloat(columnsCount)
        let tileWidth = max(44, (containerWidth - spacing * (cols + 1)) / cols)
        let targetHeight = max(60, (containerHeight - spacing * (targetRowsPerScreen + 1)) / targetRowsPerScreen)
        // Clamp aspect ratio smoothly so tiles look crisp and natural on all iPhone screens.
        let minHeight = tileWidth * 0.85
        let maxHeight = tileWidth * 1.45
        return min(max(targetHeight, minHeight), maxHeight)
    }
}

// MARK: - Security & Settings Models

enum LockMode: String, CaseIterable, Identifiable, Codable {
    case biometricAndPasscode
    case biometricOrPasscode
    case passcodeOnly

    var id: String { rawValue }

    var arabicTitle: String {
        switch self {
        case .biometricAndPasscode:
            return "بصمة الوجه + كلمة السر معاً (أعلى أمان)"
        case .biometricOrPasscode:
            return "بصمة الوجه أو كلمة السر"
        case .passcodeOnly:
            return "كلمة السر فقط"
        }
    }

    var shortDescription: String {
        switch self {
        case .biometricAndPasscode:
            return "يشترط اجتياز بصمة الوجه ثم إدخال كلمة السر السرية لفتح الخزنة"
        case .biometricOrPasscode:
            return "يفتح ببصمة الوجه فوراً، أو بكلمة السر السرية كبديل"
        case .passcodeOnly:
            return "يعتمد على كلمة السر السرية فقط في كل مرة"
        }
    }
}

enum AutoLockTimeout: Int, CaseIterable, Identifiable, Codable {
    case immediate = 0
    case seconds15 = 15
    case minute1 = 60
    case minutes5 = 300

    var id: Int { rawValue }

    var arabicTitle: String {
        switch self {
        case .immediate: return "فوراً عند الخروج من التطبيق"
        case .seconds15: return "بعد 15 ثانية"
        case .minute1: return "بعد دقيقة واحدة"
        case .minutes5: return "بعد 5 دقائق"
        }
    }
}

enum DisguiseAppIcon: String, CaseIterable, Identifiable, Codable {
    case defaultNotes = "primary"
    case calculator = "AltIconCalculator"
    case weather = "AltIconWeather"
    case tasks = "AltIconTasks"

    var id: String { rawValue }

    var alternateIconName: String? {
        self == .defaultNotes ? nil : rawValue
    }

    var arabicTitle: String {
        switch self {
        case .defaultNotes: return "مفكرتي (الافتراضي)"
        case .calculator: return "آلة حاسبة"
        case .weather: return "الطقس"
        case .tasks: return "قائمة المهام"
        }
    }

    var previewIcon: String {
        switch self {
        case .defaultNotes: return "note.text"
        case .calculator: return "plus.forwardslash.minus"
        case .weather: return "cloud.sun.fill"
        case .tasks: return "checkmark.circle.fill"
        }
    }

    var previewColor: Color {
        switch self {
        case .defaultNotes: return Color(red: 0.92, green: 0.68, blue: 0.14)
        case .calculator: return Color(red: 0.18, green: 0.22, blue: 0.29)
        case .weather: return Color(red: 0.16, green: 0.56, blue: 0.92)
        case .tasks: return Color(red: 0.18, green: 0.66, blue: 0.42)
        }
    }
}

struct VaultSettings: Codable, Equatable {
    var lockMode: LockMode = .biometricAndPasscode
    var autoLockTimeout: AutoLockTimeout = .immediate
    var photoSortOrder: MediaSortOrder = .newestFirst
    var videoSortOrder: MediaSortOrder = .newestFirst
    var photoGridDensity: GridDensityOption = .perPage12
    var videoGridDensity: GridDensityOption = .perPage12
    var showFoldersInShareExtension: Bool = true
    var openDirectlyToLockScreen: Bool = false
    var selectedIcon: DisguiseAppIcon = .defaultNotes
    var confirmBeforeExport: Bool = false
}

struct FailedAttemptLog: Identifiable, Codable {
    let id: String
    let timestamp: Date
    let reason: String

    init(id: String = UUID().uuidString, timestamp: Date = Date(), reason: String) {
        self.id = id
        self.timestamp = timestamp
        self.reason = reason
    }
}

// MARK: - Decoy Notes Model

struct DecoyNote: Identifiable, Hashable, Codable {
    let id: String
    var title: String
    var body: String
    var updatedAt: Date
    var isPinned: Bool
    var category: String

    init(
        id: String = UUID().uuidString,
        title: String,
        body: String,
        updatedAt: Date = Date(),
        isPinned: Bool = false,
        category: String = "عام"
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.updatedAt = updatedAt
        self.isPinned = isPinned
        self.category = category
    }
}

// MARK: - Share Extension Manifest & Pending Inbox Models

struct ShareFolderManifestItem: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let kind: MediaKind
    let iconName: String
    let colorHex: String
}

struct ShareFoldersManifest: Codable {
    let updatedAt: Date
    let folders: [ShareFolderManifestItem]
}

struct PendingInboxEntry: Identifiable, Codable {
    let id: String
    let kind: MediaKind
    let targetFolderId: String?
    let requestedNewFolderName: String?
    let originalFilename: String
    let fileExtension: String
    let utTypeIdentifier: String
    let encryptedMediaFilename: String
    let encryptedThumbnailFilename: String
    let originalSize: Int64
    let width: Int
    let height: Int
    let duration: Double
    let createdAt: Date
    let sealedFileKey: Data
    let encryptedChecksumSHA256: String
}

// MARK: - Integrity Check Report

struct VaultIntegrityReport {
    let totalItems: Int
    let verifiedItems: Int
    let missingFilesCount: Int
    let corruptedFilesCount: Int
    let orphanedFilesCleaned: Int
    let totalEncryptedBytes: Int64
    let databaseHealthy: Bool
    let checkedAt: Date
}

// MARK: - Folder Presets & Color Hex Helper

enum FolderPalette {
    static let colors: [String] = [
        "#3B82F6", "#10B981", "#F59E0B", "#EF4444",
        "#8B5CF6", "#EC4899", "#06B6D4", "#6366F1"
    ]

    static let icons: [String] = [
        "folder.fill", "star.fill", "heart.fill", "lock.fill",
        "person.2.fill", "briefcase.fill", "airplane", "camera.fill",
        "film.fill", "music.note.tv.fill", "doc.text.fill", "sparkles"
    ]
}

extension Color {
    init?(hex: String) {
        var sanitized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if sanitized.hasPrefix("#") {
            sanitized.removeFirst()
        }
        guard sanitized.count == 6, let rgb = UInt64(sanitized, radix: 16) else {
            return nil
        }
        let r = Double((rgb & 0xFF0000) >> 16) / 255.0
        let g = Double((rgb & 0x00FF00) >> 8) / 255.0
        let b = Double(rgb & 0x0000FF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
