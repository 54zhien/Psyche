import Compression
import CryptoKit
import Foundation
import zlib

private let logger = AppLogger(category: "Backup")

/// Sequential ZIP writer: appends entries to the package as they are produced.
final class BackupZipWriter {

    enum WriteError: LocalizedError {
        case cannotCreate(String)
        case compressionFailed

        var errorDescription: String? {
            switch self {
            case .cannotCreate(let p): return "Couldn't create the package at \(p)"
            case .compressionFailed: return "Compression failed while writing the package"
            }
        }
    }

    /// One entry, as recorded for the central directory.
    private struct Record {
        let name: String
        let crc: UInt32
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let method: UInt16
        let localHeaderOffset: UInt64
    }

    let url: URL
    private let handle: FileHandle
    private var records: [Record] = []
    private var offset: UInt64 = 0

    /// Entry names already written - the resume set, and dedup for repeated blobs within one run.
    private(set) var writtenNames: Set<String> = []


    // MARK: - Lifecycle

    /// Open a package for writing.
    init(url: URL, resumingAt: UInt64? = nil, existingNames: Set<String> = []) throws {
        self.url = url
        let fm = FileManager.default
        if resumingAt == nil || !fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: url)
            guard fm.createFile(atPath: url.path, contents: nil) else {
                throw WriteError.cannotCreate(url.path)
            }
        }
        handle = try FileHandle(forWritingTo: url)
        if let resumingAt {
            try handle.truncate(atOffset: resumingAt)
            try handle.seek(toOffset: resumingAt)
            offset = resumingAt
            writtenNames = existingNames
        }
    }

    /// Append a file. `name` is the entry path inside the package.
    @discardableResult
    func addFile(at source: URL, name: String) throws -> Bool {
        guard !writtenNames.contains(name) else { return false }
        try addStored(source: source, name: name)
        writtenNames.insert(name)
        return true
    }

    /// Append many files, computing their CRCs concurrently.
    func addFiles(_ items: [(source: URL, name: String)]) throws {
        let pending = items.filter { !writtenNames.contains($0.name) }
        guard pending.count >= Self.parallelBatchThreshold else {
            for item in pending { try addFile(at: item.source, name: item.name) }
            return
        }

        var digests: [String: (crc: UInt32, size: UInt64)] = [:]
        var firstError: Error?
        let lock = NSLock()
        let workers = min(ProcessInfo.processInfo.activeProcessorCount,
                          Self.maxPackWorkers)
        DispatchQueue.concurrentPerform(iterations: workers) { slot in
            var localCRC: [String: (crc: UInt32, size: UInt64)] = [:]
            var localError: Error?
            var index = slot
            while index < pending.count {
                let item = pending[index]
                index += workers
                autoreleasepool {
                    do {
                        let size = (try? FileManager.default.attributesOfItem(
                            atPath: item.source.path)[.size] as? UInt64) ?? 0
                        localCRC[item.name] = (try Self.crc32OfFile(at: item.source), size)
                    } catch {
                        if localError == nil { localError = error }
                    }
                }
            }
            lock.lock()
            digests.merge(localCRC) { a, _ in a }
            if let localError, firstError == nil { firstError = localError }
            lock.unlock()
        }
        if let firstError { throw firstError }

        for item in pending {
            guard !writtenNames.contains(item.name) else { continue }
            guard let d = digests[item.name] else {
                try addFile(at: item.source, name: item.name)
                continue
            }
            var intact = true
            try writeEntry(name: item.name, method: 0, crc: d.crc,
                           uncompressedSize: d.size, compressedSize: d.size) { h in
                intact = try Self.copyContents(of: item.source, into: h, expected: d.size)
            }
            if !intact {
                logger.warning("[Backup] '\(item.name)' shrank between hashing and packaging — entry padded to its declared size; it will fail CRC on restore")
            }
            writtenNames.insert(item.name)
        }
    }

    /// Below this many members, `concurrentPerform` costs more than it saves.
    private static let parallelBatchThreshold = 16

    /// Cap on hashing workers.
    private static let maxPackWorkers = 8

    /// Append in-memory bytes (manifests, indexes - always small).
    @discardableResult
    func addData(_ data: Data, name: String) throws -> Bool {
        guard !writtenNames.contains(name) else { return false }
        let crc = Self.crc32(data)
        try writeEntry(name: name, method: 0, crc: crc,
                       uncompressedSize: UInt64(data.count),
                       compressedSize: UInt64(data.count)) { h in
            try h.write(contentsOf: data)
        }
        writtenNames.insert(name)
        return true
    }

    /// Finish the package: central directory + (ZIP64) end records.
    func close() throws {
        let cdStart = offset
        var cd = Data()
        for r in records { cd.append(centralHeader(for: r)) }
        try handle.write(contentsOf: cd)
        offset += UInt64(cd.count)

        let needsZip64 = cdStart >= 0xFFFF_FFFF
            || UInt64(cd.count) >= 0xFFFF_FFFF
            || records.count >= 0xFFFF
            || records.contains { $0.localHeaderOffset >= 0xFFFF_FFFF }

        if needsZip64 {
            var z = Data()
            append32(&z, 0x0606_4B50)
            append64(&z, 44)
            append16(&z, 45); append16(&z, 45)
            append32(&z, 0); append32(&z, 0)
            append64(&z, UInt64(records.count))
            append64(&z, UInt64(records.count))
            append64(&z, UInt64(cd.count))
            append64(&z, cdStart)
            append32(&z, 0x0706_4B50)
            append32(&z, 0)
            append64(&z, offset)
            append32(&z, 1)
            try handle.write(contentsOf: z)
            offset += UInt64(z.count)
        }

        var e = Data()
        append32(&e, 0x0605_4B50)
        append16(&e, 0); append16(&e, 0)
        let count16 = UInt16(min(records.count, 0xFFFF))
        append16(&e, count16); append16(&e, count16)
        append32(&e, UInt32(min(UInt64(cd.count), 0xFFFF_FFFF)))
        append32(&e, UInt32(min(cdStart, 0xFFFF_FFFF)))
        append16(&e, 0)
        try handle.write(contentsOf: e)
        offset += UInt64(e.count)

        try handle.close()
    }

    // MARK: - Entry writing

    /// Stored: no temporary copy needed.
    private func addStored(source: URL, name: String) throws {
        let size = (try? FileManager.default.attributesOfItem(
            atPath: source.path)[.size] as? UInt64) ?? 0
        let crc = try Self.crc32OfFile(at: source)
        var intact = true
        try writeEntry(name: name, method: 0, crc: crc,
                       uncompressedSize: size, compressedSize: size) { h in
            intact = try Self.copyContents(of: source, into: h, expected: size)
        }
        if !intact {
            logger.warning("[Backup] '\(name)' shrank while being packaged — entry padded to its declared size; it will fail CRC on restore")
        }
    }

    /// Stream a member's bytes into the package, writing EXACTLY `expected` bytes - truncating a file that
    /// grew, zero-padding one that shrank.
    @discardableResult
    private static func copyContents(of source: URL, into h: FileHandle,
                                     expected: UInt64) throws -> Bool {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        var remaining = expected
        while remaining > 0 {
            let done: Bool = try autoreleasepool {
                let want = Int(min(remaining, 4 * 1024 * 1024))
                guard let chunk = try input.read(upToCount: want), !chunk.isEmpty else {
                    return true
                }
                try h.write(contentsOf: chunk)
                remaining -= UInt64(chunk.count)
                return false
            }
            if done { break }
        }
        guard remaining > 0 else { return true }
        var pad = remaining
        while pad > 0 {
            let n = Int(min(pad, 4 * 1024 * 1024))
            try autoreleasepool { try h.write(contentsOf: Data(count: n)) }
            pad -= UInt64(n)
        }
        return false
    }

    private func writeEntry(name: String, method: UInt16, crc: UInt32,
                            uncompressedSize: UInt64, compressedSize: UInt64,
                            _ body: (FileHandle) throws -> Void) throws {
        let localOffset = offset
        let nameBytes = Array(name.utf8)
        let big = uncompressedSize >= 0xFFFF_FFFF || compressedSize >= 0xFFFF_FFFF
            || localOffset >= 0xFFFF_FFFF

        var h = Data()
        append32(&h, 0x0403_4B50)
        append16(&h, big ? 45 : 20)
        append16(&h, 0)
        append16(&h, method)
        append16(&h, 0); append16(&h, 0)
        append32(&h, crc)
        append32(&h, big ? 0xFFFF_FFFF : UInt32(compressedSize))
        append32(&h, big ? 0xFFFF_FFFF : UInt32(uncompressedSize))
        append16(&h, UInt16(nameBytes.count))
        append16(&h, big ? 20 : 0)
        h.append(contentsOf: nameBytes)
        if big {
            append16(&h, 0x0001); append16(&h, 16)
            append64(&h, uncompressedSize)
            append64(&h, compressedSize)
        }
        try handle.write(contentsOf: h)
        offset += UInt64(h.count)

        try body(handle)
        offset += compressedSize

        records.append(Record(name: name, crc: crc,
                              compressedSize: compressedSize,
                              uncompressedSize: uncompressedSize,
                              method: method, localHeaderOffset: localOffset))
    }

    private func centralHeader(for r: Record) -> Data {
        let nameBytes = Array(r.name.utf8)
        var extra = Data()
        if r.uncompressedSize >= 0xFFFF_FFFF { append64(&extra, r.uncompressedSize) }
        if r.compressedSize >= 0xFFFF_FFFF { append64(&extra, r.compressedSize) }
        if r.localHeaderOffset >= 0xFFFF_FFFF { append64(&extra, r.localHeaderOffset) }

        var h = Data()
        append32(&h, 0x0201_4B50)
        append16(&h, 45)
        append16(&h, extra.isEmpty ? 20 : 45)
        append16(&h, 0)
        append16(&h, r.method)
        append16(&h, 0); append16(&h, 0)
        append32(&h, r.crc)
        append32(&h, r.compressedSize >= 0xFFFF_FFFF ? 0xFFFF_FFFF : UInt32(r.compressedSize))
        append32(&h, r.uncompressedSize >= 0xFFFF_FFFF ? 0xFFFF_FFFF : UInt32(r.uncompressedSize))
        append16(&h, UInt16(nameBytes.count))
        append16(&h, extra.isEmpty ? 0 : UInt16(extra.count + 4))
        append16(&h, 0)
        append16(&h, 0)
        append16(&h, 0); append32(&h, 0)
        append32(&h, r.localHeaderOffset >= 0xFFFF_FFFF ? 0xFFFF_FFFF : UInt32(r.localHeaderOffset))
        h.append(contentsOf: nameBytes)
        if !extra.isEmpty {
            append16(&h, 0x0001)
            append16(&h, UInt16(extra.count))
            h.append(extra)
        }
        return h
    }

    // MARK: - Primitives

    private func append16(_ d: inout Data, _ v: UInt16) {
        withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
    }
    private func append32(_ d: inout Data, _ v: UInt32) {
        withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
    }
    private func append64(_ d: inout Data, _ v: UInt64) {
        withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
    }

    /// Raw deflate (no zlib wrapper) - what ZIP method 8 expects.
    static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let cap = data.count + 64 * 1024
        var out = Data(count: cap)
        let n: Int = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(d, cap, s, data.count, nil,
                                                 COMPRESSION_ZLIB)
            }
        }
        guard n > 0, n < data.count else { return nil }
        out.removeSubrange(n...)
        return out
    }

    // MARK: - CRC32

    /// CRC32 via zlib rather than a hand-rolled table.
    private static func zCRC32(_ seed: uLong, _ data: Data) -> uLong {
        guard !data.isEmpty else { return seed }
        return data.withUnsafeBytes { buf -> uLong in
            guard let base = buf.bindMemory(to: Bytef.self).baseAddress else { return seed }
            return zlib.crc32(seed, base, uInt(buf.count))
        }
    }

    static func crc32(_ data: Data) -> UInt32 {
        UInt32(zCRC32(0, data))
    }

    static func crc32OfFile(at url: URL) throws -> UInt32 {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var c: uLong = 0
        while true {
            let done: Bool = try autoreleasepool {
                guard let chunk = try h.read(upToCount: 4 * 1024 * 1024),
                      !chunk.isEmpty else { return true }
                c = zCRC32(c, chunk)
                return false
            }
            if done { break }
        }
        return UInt32(c)
    }
}
