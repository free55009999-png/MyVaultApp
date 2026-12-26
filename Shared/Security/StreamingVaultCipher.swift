import Foundation
import CryptoKit

/// Streaming AES-256-GCM authenticated chunked file cipher.
/// - Uses constant ~2MB memory even for multi-gigabyte 4K videos (safe inside iOS Share Extensions).
/// - Supports O(1) random-access byte-range decryption for in-memory AVPlayer playback without writing plaintext to disk.
/// - Authenticates every chunk with AAD (magic + chunkIndex + isFinal) to prevent truncation, reordering, or silent corruption.
enum StreamingVaultCipher {
    static let magicBytes: [UInt8] = [0x53, 0x56, 0x46, 0x31] // "SVF1"
    static let formatVersion: UInt16 = 1
    static let headerSize: Int = 64
    static let defaultChunkSize: UInt32 = 1_048_576 // 1 MiB
    static let gcmTagSize: Int = 16

    struct FileHeader {
        let version: UInt16
        let chunkSize: UInt32
        let originalFileSize: UInt64
        let noncePrefix: Data // 8 bytes

        var totalChunks: Int {
            if originalFileSize == 0 { return 1 }
            let cs = UInt64(chunkSize)
            return Int((originalFileSize + cs - 1) / cs)
        }

        func serialize() -> Data {
            var data = Data(capacity: headerSize)
            data.append(contentsOf: magicBytes)
            var verBE = version.bigEndian
            data.append(Data(bytes: &verBE, count: 2))
            var csBE = chunkSize.bigEndian
            data.append(Data(bytes: &csBE, count: 4))
            var sizeBE = originalFileSize.bigEndian
            data.append(Data(bytes: &sizeBE, count: 8))
            data.append(noncePrefix.prefix(8))
            if data.count < headerSize {
                data.append(Data(repeating: 0, count: headerSize - data.count))
            }
            return data
        }

        static func parse(from data: Data) throws -> FileHeader {
            guard data.count >= headerSize else {
                throw CipherError.invalidHeader
            }
            let magic = Array(data[0..<4])
            guard magic == magicBytes else {
                throw CipherError.invalidHeader
            }
            let version = data.readUInt16BE(at: 4)
            guard version == formatVersion else {
                throw CipherError.unsupportedVersion(version)
            }
            let chunkSize = data.readUInt32BE(at: 6)
            guard chunkSize >= 4096 && chunkSize <= 16_777_216 else {
                throw CipherError.invalidHeader
            }
            let originalSize = data.readUInt64BE(at: 10)
            let noncePrefix = Data(data[18..<26])
            return FileHeader(
                version: version,
                chunkSize: chunkSize,
                originalFileSize: originalSize,
                noncePrefix: noncePrefix
            )
        }
    }

    struct EncryptionResult {
        let originalSize: Int64
        let encryptedSize: Int64
        let encryptedSHA256: String
    }

    enum CipherError: LocalizedError {
        case invalidHeader
        case unsupportedVersion(UInt16)
        case truncatedChunk
        case authenticationFailed
        case ioFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidHeader: return "ترويسة الملف المشفر غير صالحة"
            case .unsupportedVersion(let v): return "إصدار تشفير غير مدعوم (\(v))"
            case .truncatedChunk: return "الملف المشفر غير مكتمل أو تالف"
            case .authenticationFailed: return "فشل التحقق من سلامة التشفير أو المفتاح غير مطابق"
            case .ioFailed(let msg): return "خطأ في قراءة أو كتابة الملف: \(msg)"
            }
        }
    }

    // MARK: - Small Data Helpers (Thumbnails, Keys, Metadata)

    static func encryptData(_ plaintext: Data, using key: SymmetricKey) throws -> Data {
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else {
            throw CipherError.authenticationFailed
        }
        return combined
    }

    static func decryptData(_ ciphertext: Data, using key: SymmetricKey) throws -> Data {
        let box = try AES.GCM.SealedBox(combined: ciphertext)
        return try AES.GCM.open(box, using: key)
    }

    // MARK: - Streaming File Encryption (Atomic Write)

    static func encryptFile(
        sourceURL: URL,
        destinationURL: URL,
        key: SymmetricKey,
        chunkSize: UInt32 = defaultChunkSize
    ) throws -> EncryptionResult {
        let fm = FileManager.default
        let attrs = try fm.attributesOfItem(atPath: sourceURL.path)
        let originalSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0

        var prefixBytes = [UInt8](repeating: 0, count: 8)
        let status = SecRandomCopyBytes(kSecRandomDefault, prefixBytes.count, &prefixBytes)
        guard status == errSecSuccess else {
            throw CipherError.ioFailed("تعذر توليد القيم العشوائية الآمنة")
        }

        let header = FileHeader(
            version: formatVersion,
            chunkSize: chunkSize,
            originalFileSize: originalSize,
            noncePrefix: Data(prefixBytes)
        )

        let tempURL = destinationURL
            .deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).svtmp")

        fm.createFile(atPath: tempURL.path, contents: nil, attributes: [
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
        ])

        defer {
            if fm.fileExists(atPath: tempURL.path) {
                try? fm.removeItem(at: tempURL)
            }
        }

        let inputHandle = try FileHandle(forReadingFrom: sourceURL)
        defer { try? inputHandle.close() }

        let outputHandle = try FileHandle(forWritingTo: tempURL)
        var didCloseOutput = false
        defer {
            if !didCloseOutput {
                try? outputHandle.close()
            }
        }

        var hasher = SHA256()
        let headerData = header.serialize()
        try outputHandle.write(contentsOf: headerData)
        hasher.update(data: headerData)

        var totalWritten: Int64 = Int64(headerData.count)
        var chunkIndex: UInt32 = 0
        var bytesProcessed: UInt64 = 0
        let csInt = Int(chunkSize)

        if originalSize == 0 {
            let aad = makeAAD(chunkIndex: 0, isFinal: true)
            let nonce = try makeNonce(prefix: header.noncePrefix, chunkIndex: 0)
            let sealed = try AES.GCM.seal(Data(), using: key, nonce: nonce, authenticating: aad)
            let block = sealed.ciphertext + sealed.tag
            try outputHandle.write(contentsOf: block)
            hasher.update(data: block)
            totalWritten += Int64(block.count)
        } else {
            while bytesProcessed < originalSize {
                try autoreleasepool {
                    guard let plainChunk = try inputHandle.read(upToCount: csInt), !plainChunk.isEmpty else {
                        throw CipherError.ioFailed("توقفت القراءة قبل نهاية الملف الأصلي")
                    }
                    bytesProcessed += UInt64(plainChunk.count)
                    let isFinal = (bytesProcessed >= originalSize)
                    let aad = makeAAD(chunkIndex: chunkIndex, isFinal: isFinal)
                    let nonce = try makeNonce(prefix: header.noncePrefix, chunkIndex: chunkIndex)
                    let sealed = try AES.GCM.seal(plainChunk, using: key, nonce: nonce, authenticating: aad)

                    var block = Data(capacity: sealed.ciphertext.count + gcmTagSize)
                    block.append(sealed.ciphertext)
                    block.append(sealed.tag)

                    try outputHandle.write(contentsOf: block)
                    hasher.update(data: block)
                    totalWritten += Int64(block.count)
                    chunkIndex += 1
                }
            }
        }

        try outputHandle.synchronize()
        try outputHandle.close()
        didCloseOutput = true

        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: destinationURL)
        }

        let digestHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return EncryptionResult(
            originalSize: Int64(originalSize),
            encryptedSize: totalWritten,
            encryptedSHA256: digestHex
        )
    }

    // MARK: - Streaming File Decryption (Atomic Write for Export)

    static func decryptFile(sourceURL: URL, destinationURL: URL, key: SymmetricKey) throws {
        let fm = FileManager.default
        let inputHandle = try FileHandle(forReadingFrom: sourceURL)
        defer { try? inputHandle.close() }

        guard let headerData = try inputHandle.read(upToCount: headerSize) else {
            throw CipherError.invalidHeader
        }
        let header = try FileHeader.parse(from: headerData)

        let tempURL = destinationURL
            .deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).svout")
        fm.createFile(atPath: tempURL.path, contents: nil, attributes: [
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
        ])

        defer {
            if fm.fileExists(atPath: tempURL.path) {
                try? fm.removeItem(at: tempURL)
            }
        }

        let outputHandle = try FileHandle(forWritingTo: tempURL)
        var didCloseOutput = false
        defer {
            if !didCloseOutput {
                try? outputHandle.close()
            }
        }

        let totalChunks = header.totalChunks
        let csU64 = UInt64(header.chunkSize)

        for index in 0..<totalChunks {
            try autoreleasepool {
                let isFinal = (index == totalChunks - 1)
                let expectedPlainLen: Int
                if header.originalFileSize == 0 {
                    expectedPlainLen = 0
                } else if isFinal {
                    let remainder = header.originalFileSize % csU64
                    expectedPlainLen = remainder == 0 ? Int(header.chunkSize) : Int(remainder)
                } else {
                    expectedPlainLen = Int(header.chunkSize)
                }

                let readLen = expectedPlainLen + gcmTagSize
                guard let encryptedBlock = try inputHandle.read(upToCount: readLen),
                      encryptedBlock.count == readLen else {
                    throw CipherError.truncatedChunk
                }

                let ciphertext = encryptedBlock.prefix(expectedPlainLen)
                let tag = encryptedBlock.suffix(gcmTagSize)
                let nonce = try makeNonce(prefix: header.noncePrefix, chunkIndex: UInt32(index))
                let aad = makeAAD(chunkIndex: UInt32(index), isFinal: isFinal)
                let sealedBox = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
                let plaintext = try AES.GCM.open(sealedBox, using: key, authenticating: aad)

                if !plaintext.isEmpty {
                    try outputHandle.write(contentsOf: plaintext)
                }
            }
        }

        try outputHandle.synchronize()
        try outputHandle.close()
        didCloseOutput = true

        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: destinationURL)
        }
    }

    // MARK: - In-Memory Complete File Decryption (For Photos)

    static func decryptFileToData(sourceURL: URL, key: SymmetricKey) throws -> Data {
        let handle = try FileHandle(forReadingFrom: sourceURL)
        defer { try? handle.close() }
        guard let headerData = try handle.read(upToCount: headerSize) else {
            throw CipherError.invalidHeader
        }
        let header = try FileHeader.parse(from: headerData)
        return try decryptRange(handle: handle, header: header, key: key, offset: 0, length: Int(header.originalFileSize))
    }

    // MARK: - Random-Access Byte-Range Decryption (For AVPlayer Streaming)

    static func readHeader(from sourceURL: URL) throws -> FileHeader {
        let handle = try FileHandle(forReadingFrom: sourceURL)
        defer { try? handle.close() }
        guard let headerData = try handle.read(upToCount: headerSize) else {
            throw CipherError.invalidHeader
        }
        return try FileHeader.parse(from: headerData)
    }

    static func decryptRange(
        handle: FileHandle,
        header: FileHeader,
        key: SymmetricKey,
        offset: UInt64,
        length: Int
    ) throws -> Data {
        guard length > 0, offset < header.originalFileSize else {
            return Data()
        }

        let clampedLength = Int(min(UInt64(length), header.originalFileSize - offset))
        guard clampedLength > 0 else { return Data() }

        let csU64 = UInt64(header.chunkSize)
        let encryptedChunkStride = csU64 + UInt64(gcmTagSize)
        let startChunk = Int(offset / csU64)
        let endChunk = Int((offset + UInt64(clampedLength) - 1) / csU64)
        let totalChunks = header.totalChunks

        var result = Data(capacity: clampedLength)

        for chunkIdx in startChunk...endChunk {
            let isFinal = (chunkIdx == totalChunks - 1)
            let expectedPlainLen: Int
            if isFinal {
                let remainder = header.originalFileSize % csU64
                expectedPlainLen = remainder == 0 ? Int(header.chunkSize) : Int(remainder)
            } else {
                expectedPlainLen = Int(header.chunkSize)
            }

            let fileOffset = UInt64(headerSize) + UInt64(chunkIdx) * encryptedChunkStride
            try handle.seek(toOffset: fileOffset)

            let readLen = expectedPlainLen + gcmTagSize
            guard let block = try handle.read(upToCount: readLen), block.count == readLen else {
                throw CipherError.truncatedChunk
            }

            let ciphertext = block.prefix(expectedPlainLen)
            let tag = block.suffix(gcmTagSize)
            let nonce = try makeNonce(prefix: header.noncePrefix, chunkIndex: UInt32(chunkIdx))
            let aad = makeAAD(chunkIndex: UInt32(chunkIdx), isFinal: isFinal)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            let plainChunk = try AES.GCM.open(box, using: key, authenticating: aad)

            let chunkStartInPlainFile = UInt64(chunkIdx) * csU64
            let sliceStart = chunkIdx == startChunk ? Int(offset - chunkStartInPlainFile) : 0
            let remainingNeeded = clampedLength - result.count
            let sliceEnd = min(plainChunk.count, sliceStart + remainingNeeded)

            if sliceEnd > sliceStart {
                result.append(plainChunk[sliceStart..<sliceEnd])
            }
        }

        return result
    }

    // MARK: - Integrity Verification

    static func sha256OfFile(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try autoreleasepool { try handle.read(upToCount: 524_288) }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Private Nonce & AAD Builders

    private static func makeNonce(prefix: Data, chunkIndex: UInt32) throws -> AES.GCM.Nonce {
        var bytes = Data(capacity: 12)
        bytes.append(prefix.prefix(8))
        var idxBE = chunkIndex.bigEndian
        bytes.append(Data(bytes: &idxBE, count: 4))
        return try AES.GCM.Nonce(data: bytes)
    }

    private static func makeAAD(chunkIndex: UInt32, isFinal: Bool) -> Data {
        var aad = Data(capacity: 9)
        aad.append(contentsOf: magicBytes)
        var idxBE = chunkIndex.bigEndian
        aad.append(Data(bytes: &idxBE, count: 4))
        aad.append(isFinal ? 1 : 0)
        return aad
    }
}

// MARK: - Safe Big-Endian Binary Readers

private extension Data {
    func readUInt16BE(at offset: Int) -> UInt16 {
        let b0 = UInt16(self[startIndex + offset]) << 8
        let b1 = UInt16(self[startIndex + offset + 1])
        return b0 | b1
    }

    func readUInt32BE(at offset: Int) -> UInt32 {
        var value: UInt32 = 0
        for i in 0..<4 {
            value = (value << 8) | UInt32(self[startIndex + offset + i])
        }
        return value
    }

    func readUInt64BE(at offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for i in 0..<8 {
            value = (value << 8) | UInt64(self[startIndex + offset + i])
        }
        return value
    }
}
