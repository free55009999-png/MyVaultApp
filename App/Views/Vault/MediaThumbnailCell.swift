import SwiftUI
import UIKit
import CryptoKit

/// High-clarity decrypted thumbnail tile with smooth in-memory caching, video duration badge, and multi-select state.
struct MediaThumbnailCell: View {
    let item: VaultMediaItem
    let masterKey: SymmetricKey?
    let tileHeight: CGFloat
    let isSelecting: Bool
    let isSelected: Bool

    @State private var image: UIImage? = nil

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color(UIColor.secondarySystemFill)

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: tileHeight, maxHeight: tileHeight)
                    .clipped()
            } else {
                VStack {
                    Image(systemName: item.kind == .photo ? "photo" : "video")
                        .font(.title3)
                        .foregroundColor(.secondary.opacity(0.6))
                }
                .frame(maxWidth: .infinity, minHeight: tileHeight, maxHeight: tileHeight)
            }

            // Crisp video indicator + duration badge
            if item.kind == .video {
                LinearGradient(
                    colors: [.clear, .black.opacity(0.62)],
                    startPoint: .center,
                    endPoint: .bottom
                )
                .frame(height: 36)

                HStack(spacing: 4) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text(item.formattedDuration.isEmpty ? "فيديو" : item.formattedDuration)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundColor(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.black.opacity(0.55)))
                .padding(6)
            }

            // Multi-select overlay badge
            if isSelecting {
                Color.black.opacity(isSelected ? 0.24 : 0.04)

                VStack {
                    HStack {
                        Spacer()
                        ZStack {
                            Circle()
                                .fill(isSelected ? Color.blue : Color.black.opacity(0.45))
                                .frame(width: 24, height: 24)
                            Circle()
                                .stroke(Color.white, lineWidth: 1.8)
                                .frame(width: 24, height: 24)
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(.white)
                            }
                        }
                        .padding(6)
                    }
                    Spacer()
                }
            }
        }
        .frame(height: tileHeight)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isSelected && isSelecting ? Color.blue : Color.clear, lineWidth: 2.5)
        )
        .contentShape(Rectangle())
        .task(id: item.id) {
            await loadThumbnail()
        }
    }

    private func loadThumbnail() async {
        if let cached = VaultThumbnailCache.shared.image(for: item.id) {
            image = cached
            return
        }
        guard let key = masterKey else { return }
        let loaded = await Task.detached(priority: .userInitiated) {
            VaultThumbnailCache.shared.loadDecryptedThumbnail(for: item, masterKey: key)
        }.value
        if !Task.isCancelled {
            image = loaded
        }
    }
}

/// Asynchronous folder cover thumbnail loader (shows a crisp cover of the newest photo/video inside the folder).
struct FolderCoverThumbnailView: View {
    let coverItemId: String?
    let fallbackIcon: String
    let accentColor: Color
    let masterKey: SymmetricKey?

    @State private var coverImage: UIImage? = nil

    var body: some View {
        ZStack {
            accentColor.opacity(0.14)

            if let coverImage {
                Image(uiImage: coverImage)
                    .resizable()
                    .scaledToFill()
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .clipped()
            } else {
                Image(systemName: fallbackIcon)
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundColor(accentColor)
            }
        }
        .task(id: coverItemId) {
            await loadCover()
        }
    }

    private func loadCover() async {
        guard let coverId = coverItemId else {
            coverImage = nil
            return
        }
        if let cached = VaultThumbnailCache.shared.image(for: coverId) {
            coverImage = cached
            return
        }
        guard let key = masterKey else { return }
        let loaded: UIImage? = await Task.detached(priority: .utility) {
            guard let item = try? VaultDatabase.shared.fetchMediaItem(id: coverId) else { return nil }
            return VaultThumbnailCache.shared.loadDecryptedThumbnail(for: item, masterKey: key)
        }.value
        if !Task.isCancelled {
            coverImage = loaded
        }
    }
}
