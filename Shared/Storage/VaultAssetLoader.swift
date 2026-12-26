import Foundation
import AVFoundation
import CryptoKit
import UniformTypeIdentifiers

/// Streams AES-256-GCM encrypted video files directly into AVPlayer in-memory via byte-range decryption.
/// Zero plaintext video data is ever written to the iPhone filesystem during playback!
final class EncryptedVideoResourceLoader: NSObject, AVAssetResourceLoaderDelegate {
    private let encryptedFileURL: URL
    private let fileKey: SymmetricKey
    private let contentUTType: String
    private let header: StreamingVaultCipher.FileHeader
    private let workerQueue = DispatchQueue(label: "com.safevault.dailynotes.videostream", qos: .userInitiated)
    private var fileHandle: FileHandle?

    init(item: VaultMediaItem, fileKey: SymmetricKey) throws {
        self.encryptedFileURL = item.encryptedFileURL
        self.fileKey = fileKey
        self.contentUTType = item.utTypeIdentifier.isEmpty ? UTType.mpeg4Movie.identifier : item.utTypeIdentifier
        self.header = try StreamingVaultCipher.readHeader(from: item.encryptedFileURL)
        self.fileHandle = try FileHandle(forReadingFrom: item.encryptedFileURL)
        super.init()
    }

    deinit {
        close()
    }

    func close() {
        workerQueue.sync {
            try? fileHandle?.close()
            fileHandle = nil
        }
    }

    /// Creates a ready-to-play AVURLAsset backed by this encrypted resource loader.
    func makeAsset(for item: VaultMediaItem) -> AVURLAsset {
        let ext = item.fileExtension.isEmpty ? "mp4" : item.fileExtension
        let url = URL(string: "\(VaultConfiguration.streamingScheme)://vault/\(item.id).\(ext)")!
        let asset = AVURLAsset(url: url)
        asset.resourceLoader.setDelegate(self, queue: workerQueue)
        return asset
    }

    // MARK: - AVAssetResourceLoaderDelegate

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        if let infoRequest = loadingRequest.contentInformationRequest {
            infoRequest.contentType = contentUTType
            infoRequest.contentLength = Int64(header.originalFileSize)
            infoRequest.isByteRangeAccessSupported = true
        }

        guard let dataRequest = loadingRequest.dataRequest else {
            loadingRequest.finishLoading()
            return true
        }

        guard let handle = fileHandle else {
            loadingRequest.finishLoading(with: NSError(domain: "EncryptedVideoResourceLoader", code: -1))
            return true
        }

        let startOffset = UInt64(max(0, dataRequest.currentOffset))
        let requestedTotal: UInt64
        if dataRequest.requestsAllDataToEndOfResource {
            requestedTotal = header.originalFileSize > startOffset ? (header.originalFileSize - startOffset) : 0
        } else {
            requestedTotal = UInt64(max(0, dataRequest.requestedLength))
        }

        var remaining = requestedTotal
        var cursor = startOffset
        let sliceSize: UInt64 = 524_288 // Stream 512KB decrypted chunks at a time for low RAM

        do {
            while remaining > 0 {
                if loadingRequest.isCancelled {
                    return true
                }
                let toRead = Int(min(sliceSize, remaining))
                let decrypted = try StreamingVaultCipher.decryptRange(
                    handle: handle,
                    header: header,
                    key: fileKey,
                    offset: cursor,
                    length: toRead
                )
                if decrypted.isEmpty {
                    break
                }
                dataRequest.respond(with: decrypted)
                cursor += UInt64(decrypted.count)
                remaining -= UInt64(decrypted.count)
            }
            loadingRequest.finishLoading()
        } catch {
            loadingRequest.finishLoading(with: error)
        }

        return true
    }
}
