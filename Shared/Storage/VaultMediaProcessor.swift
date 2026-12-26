import Foundation
import UIKit
import ImageIO
import AVFoundation
import UniformTypeIdentifiers
import CryptoKit

/// Generates crisp high-clarity thumbnails and extracts accurate metadata with minimal memory footprint.
enum VaultMediaProcessor {
    struct MediaMetadata {
        let width: Int
        let height: Int
        let duration: Double
        let thumbnailJPEG: Data
        let utTypeIdentifier: String
        let fileExtension: String
    }

    /// Processes a photo file on disk using ImageIO (low RAM even for 48MP photos) and creates a crisp JPEG thumbnail.
    static func processPhoto(at url: URL) throws -> MediaMetadata {
        let ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension.lowercased()
        let utType = UTType(filenameExtension: ext)?.identifier ?? UTType.jpeg.identifier

        var width = 0
        var height = 0
        var thumbData = Data()

        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                let rawW = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
                let rawH = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
                let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
                // Swap width/height for rotated EXIF orientations (5, 6, 7, 8)
                if orientation >= 5 && orientation <= 8 {
                    width = rawH
                    height = rawW
                } else {
                    width = rawW
                    height = rawH
                }
            }

            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 560
            ]
            if let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
                let uiImage = UIImage(cgImage: cgThumb)
                thumbData = uiImage.jpegData(compressionQuality: 0.84) ?? Data()
                if width == 0 || height == 0 {
                    width = cgThumb.width
                    height = cgThumb.height
                }
            }
        }

        if thumbData.isEmpty, let fallbackImage = UIImage(contentsOfFile: url.path) {
            width = Int(fallbackImage.size.width * fallbackImage.scale)
            height = Int(fallbackImage.size.height * fallbackImage.scale)
            thumbData = resizeImageToJPEG(fallbackImage, maxPixel: 560)
        }

        return MediaMetadata(
            width: width,
            height: height,
            duration: 0,
            thumbnailJPEG: thumbData,
            utTypeIdentifier: utType,
            fileExtension: ext
        )
    }

    /// Processes a video file on disk to extract dimensions, duration, and a sharp representative frame thumbnail.
    static func processVideo(at url: URL) async throws -> MediaMetadata {
        let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension.lowercased()
        let utType = UTType(filenameExtension: ext)?.identifier ?? UTType.mpeg4Movie.identifier

        let asset = AVURLAsset(url: url)
        let durationTime = try await asset.load(.duration)
        let durationSeconds = durationTime.seconds.isFinite && durationTime.seconds >= 0 ? durationTime.seconds : 0

        var width = 0
        var height = 0
        if let tracks = try? await asset.loadTracks(withMediaType: .video), let videoTrack = tracks.first {
            let naturalSize = (try? await videoTrack.load(.naturalSize)) ?? .zero
            let transform = (try? await videoTrack.load(.preferredTransform)) ?? .identity
            let transformed = naturalSize.applying(transform)
            width = Int(abs(transformed.width).rounded())
            height = Int(abs(transformed.height).rounded())
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1.0, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1.0, preferredTimescale: 600)

        let captureSec = durationSeconds > 1.0 ? min(0.8, durationSeconds * 0.15) : 0.0
        let captureTime = CMTime(seconds: captureSec, preferredTimescale: 600)

        var thumbData = Data()
        if let cgImage = try? await generateFrame(generator: generator, at: captureTime) {
            let uiImage = UIImage(cgImage: cgImage)
            thumbData = uiImage.jpegData(compressionQuality: 0.84) ?? Data()
        } else if let cgImage = try? await generateFrame(generator: generator, at: .zero) {
            let uiImage = UIImage(cgImage: cgImage)
            thumbData = uiImage.jpegData(compressionQuality: 0.84) ?? Data()
        }

        return MediaMetadata(
            width: width,
            height: height,
            duration: durationSeconds,
            thumbnailJPEG: thumbData,
            utTypeIdentifier: utType,
            fileExtension: ext
        )
    }

    private static func generateFrame(generator: AVAssetImageGenerator, at time: CMTime) async throws -> CGImage {
        try await withCheckedThrowingContinuation { continuation in
            generator.generateCGImageAsynchronously(for: time) { cgImage, _, error in
                if let cgImage {
                    continuation.resume(returning: cgImage)
                } else {
                    continuation.resume(throwing: error ?? NSError(domain: "VaultMediaProcessor", code: -1))
                }
            }
        }
    }

    private static func resizeImageToJPEG(_ image: UIImage, maxPixel: CGFloat) -> Data {
        let maxSide = max(image.size.width, image.size.height)
        guard maxSide > 0 else { return Data() }
        let scale = min(1.0, maxPixel / maxSide)
        let targetSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return rendered.jpegData(compressionQuality: 0.84) ?? Data()
    }
}

// MARK: - Ephemeral In-Memory Decrypted Thumbnail Cache (Wiped Instantly on Vault Lock)

final class VaultThumbnailCache {
    static let shared = VaultThumbnailCache()

    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 400
        cache.totalCostLimit = 80 * 1024 * 1024 // 80 MB RAM cap
    }

    func image(for itemId: String) -> UIImage? {
        cache.object(forKey: itemId as NSString)
    }

    func store(_ image: UIImage, for itemId: String) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: itemId as NSString, cost: max(1, cost))
    }

    func remove(for itemId: String) {
        cache.removeObject(forKey: itemId as NSString)
    }

    func purgeAll() {
        cache.removeAllObjects()
    }

    /// Decrypts and decodes an item's thumbnail into memory using the unlocked Master Key.
    func loadDecryptedThumbnail(for item: VaultMediaItem, masterKey: SymmetricKey) -> UIImage? {
        if let cached = image(for: item.id) {
            return cached
        }
        guard let encryptedData = try? Data(contentsOf: item.thumbnailFileURL),
              let fileKey = try? VaultKeyManager.shared.unwrapFileKey(item.wrappedItemKey, with: masterKey),
              let plainData = try? StreamingVaultCipher.decryptData(encryptedData, using: fileKey),
              let uiImage = UIImage(data: plainData) else {
            return nil
        }
        store(uiImage, for: item.id)
        return uiImage
    }
}
