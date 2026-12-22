//
//  SkillZipPackager.swift
//  Psyche
//

import Foundation
import SQLite3
import Compression
import zlib

// BEGIN SkillZipPackaging

/// Packs a skill directory into a ZIP file for CloudSync, off the main thread.
final class SkillZipPackager: @unchecked Sendable {
    static let shared = SkillZipPackager(
        cacheDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("skill-zip", isDirectory: true))

    /// One file that goes into the archive.
    struct Entry {
        let relativePath: String
        let url: URL
        let size: Int
        let modified: Date
    }

    private let cacheDirectory: URL
    private let lock = NSLock()
    /// skillId -> what the file in `cacheDirectory` was built from.
    private var built: [String: (fingerprint: String, size: Int)] = [:]

    init(cacheDirectory: URL) {
        self.cacheDirectory = cacheDirectory
    }

    /// The regular files under `skillDir` that are synced, SKILL.md first and the rest by path, plus the
    /// names of the directories left out.
    static func listFiles(in skillDir: URL, isExcludedDir: (String) -> Bool) -> (entries: [Entry], skippedDirs: [String]) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(
            at: skillDir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return ([], []) }

        let dirComponents = skillDir.standardizedFileURL.pathComponents
        var entries: [Entry] = []
        var skippedDirs: [String] = []
        for case let fileURL as URL in enumerator {
            let lastComponent = fileURL.lastPathComponent
            if isExcludedDir(lastComponent) {
                enumerator.skipDescendants()
                skippedDirs.append(lastComponent)
                continue
            }
            let values = try? fileURL.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }

            let fileComponents = fileURL.standardizedFileURL.pathComponents
            guard fileComponents.count > dirComponents.count else { continue }
            let rel = fileComponents[dirComponents.count...].joined(separator: "/")
            entries.append(Entry(relativePath: rel, url: fileURL,
                                 size: values?.fileSize ?? -1,
                                 modified: values?.contentModificationDate ?? .distantPast))
        }
        entries.sort { a, b in
            if a.relativePath == "SKILL.md" { return true }
            if b.relativePath == "SKILL.md" { return false }
            return a.relativePath < b.relativePath
        }
        return (entries, skippedDirs)
    }

    /// Changes when a file is added, removed, renamed, resized or rewritten.
    static func fingerprint(of entries: [Entry]) -> String {
        entries.map {
            "\($0.relativePath)|\($0.size)|\($0.modified.timeIntervalSinceReferenceDate.bitPattern)"
        }.joined(separator: "\n")
    }

    /// The skill's ZIP file, built or reused. nil when the directory is missing, holds no files, or the
    /// file could not be written.
    func zipFile(skillId: String, skillDir: URL,
                 isExcludedDir: (String) -> Bool, log: (String) -> Void) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: skillDir.path) else {
            log("[ZIP] '\(skillId)' directory missing — cannot build ZIP")
            return nil
        }
        let started = Date()
        let (entries, skippedDirs) = Self.listFiles(in: skillDir, isExcludedDir: isExcludedDir)
        if !skippedDirs.isEmpty {
            log("[ZIP] '\(skillId)' excluded dirs: \(skippedDirs.joined(separator: ", "))")
        }
        guard !entries.isEmpty else {
            log("[ZIP] '\(skillId)' no files found — returning nil")
            return nil
        }

        let destination = cacheDirectory.appendingPathComponent("\(skillId).zip")
        let fingerprint = Self.fingerprint(of: entries)
        lock.lock()
        let previous = built[skillId]
        lock.unlock()
        if let previous, previous.fingerprint == fingerprint,
           let onDisk = (try? fm.attributesOfItem(atPath: destination.path))?[.size] as? Int,
           onDisk == previous.size {
            log("[ZIP] '\(skillId)' unchanged since the last build — reusing \(onDisk) bytes (\(entries.count) files)")
            return destination
        }

        var files: [(relativePath: String, data: Data)] = []
        files.reserveCapacity(entries.count)
        var matchesListing = true
        for entry in entries {
            guard let data = try? Data(contentsOf: entry.url) else {
                matchesListing = false
                continue
            }
            if data.count != entry.size { matchesListing = false }
            files.append((relativePath: entry.relativePath, data: data))
        }
        guard !files.isEmpty else {
            log("[ZIP] '\(skillId)' no files found — returning nil")
            return nil
        }

        let totalBytes = files.reduce(0) { $0 + $1.data.count }
        let fileList = files.map { "\($0.relativePath) (\($0.data.count)B)" }.joined(separator: ", ")
        log("[ZIP] '\(skillId)' packing \(files.count) files (\(totalBytes) bytes raw): \(fileList)")

        let zipData = Self.buildZipArchive(files: files)
        do {
            try fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try zipData.write(to: destination, options: .atomic)
        } catch {
            log("[ZIP] '\(skillId)' could not write the ZIP: \(error.localizedDescription)")
            lock.lock()
            built[skillId] = nil
            lock.unlock()
            return nil
        }
        lock.lock()
        built[skillId] = matchesListing ? (fingerprint, zipData.count) : nil
        lock.unlock()
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        log("[ZIP] '\(skillId)' ZIP built: \(zipData.count) bytes in \(ms)ms")
        return destination
    }

    // MARK: Minimal ZIP writer

    /// Build a ZIP archive in memory from a list of (relativePath, data) pairs.
    static func buildZipArchive(files: [(relativePath: String, data: Data)]) -> Data {
        var archive = Data()
        archive.reserveCapacity(files.reduce(22) { $0 + $1.data.count + 76 + 2 * $1.relativePath.utf8.count })
        var centralDirectory = Data()
        var offset: UInt32 = 0

        for file in files {
            let nameData = Data(file.relativePath.utf8)
            let nameLen = UInt16(nameData.count)
            let fileSize = UInt32(file.data.count)
            let crc = crc32(file.data)

            var local = Data()
            local.appendU32(0x04034B50)
            local.appendU16(20)
            local.appendU16(0)
            local.appendU16(0)
            local.appendU16(0)
            local.appendU16(0)
            local.appendU32(crc)
            local.appendU32(fileSize)    // compressed size
            local.appendU32(fileSize)    // uncompressed size
            local.appendU16(nameLen)
            local.appendU16(0)
            local.append(nameData)

            var cd = Data()
            cd.appendU32(0x02014B50)
            cd.appendU16(20)
            cd.appendU16(20)
            cd.appendU16(0)
            cd.appendU16(0)
            cd.appendU16(0)
            cd.appendU16(0)
            cd.appendU32(crc)
            cd.appendU32(fileSize)       // compressed size
            cd.appendU32(fileSize)       // uncompressed size
            cd.appendU16(nameLen)
            cd.appendU16(0)
            cd.appendU16(0)
            cd.appendU16(0)
            cd.appendU16(0)
            cd.appendU32(0)
            cd.appendU32(offset)
            cd.append(nameData)

            archive.append(local)
            archive.append(file.data)
            centralDirectory.append(cd)
            offset += UInt32(local.count) + fileSize
        }

        let cdOffset = offset
        let cdSize = UInt32(centralDirectory.count)
        archive.append(centralDirectory)

        var eocd = Data()
        eocd.appendU32(0x06054B50)
        eocd.appendU16(0)
        eocd.appendU16(0)
        eocd.appendU16(UInt16(files.count))
        eocd.appendU16(UInt16(files.count))
        eocd.appendU32(cdSize)
        eocd.appendU32(cdOffset)
        eocd.appendU16(0)
        archive.append(eocd)

        return archive
    }

    /// CRC-32 (ISO 3309 / ITU-T V.42), by zlib.
    static func crc32(_ data: Data) -> UInt32 {
        guard !data.isEmpty else { return 0 }
        return data.withUnsafeBytes { buf -> UInt32 in
            guard let base = buf.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            return UInt32(truncatingIfNeeded: zlib.crc32(0, base, uInt(buf.count)))
        }
    }
}

private extension Data {
    mutating func appendU16(_ value: UInt16) {
        var v = value.littleEndian
        append(Data(bytes: &v, count: 2))
    }
    mutating func appendU32(_ value: UInt32) {
        var v = value.littleEndian
        append(Data(bytes: &v, count: 4))
    }
}
// END SkillZipPackaging
