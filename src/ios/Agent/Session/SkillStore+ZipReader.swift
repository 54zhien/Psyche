//
//  SkillStore+ZipReader.swift
//  PsycheApp
//
//  Minimal in-memory ZIP reader for SkillStore (split from SkillStore.swift).
//

import Foundation
import SQLite3
import Compression
import zlib

// MARK: - Minimal ZIP Reader (in-memory)

extension SkillStore {
    struct ZipEntry {
        let name: String
        let isDirectory: Bool
        let data: Data
    }

    static func readZipEntries(data: Data) throws -> [ZipEntry] {
        guard data.count >= 22 else { throw SkillError.invalidArchive }

        var eocdOffset = -1
        let searchStart = max(0, data.count - 65557)
        for i in stride(from: data.count - 22, through: searchStart, by: -1) {
            if data[i] == 0x50 && data[i+1] == 0x4B && data[i+2] == 0x05 && data[i+3] == 0x06 {
                eocdOffset = i
                break
            }
        }
        guard eocdOffset >= 0 else { throw SkillError.invalidArchive }

        let entryCount = readU16(data, at: eocdOffset + 10)
        let cdOffset = Int(readU32(data, at: eocdOffset + 16))

        var entries: [ZipEntry] = []
        var pos = cdOffset

        for _ in 0..<entryCount {
            guard pos + 46 <= data.count else { break }
            let sig = readU32(data, at: pos)
            guard sig == 0x02014B50 else { break }

            let method = readU16(data, at: pos + 10)
            let compSize = Int(readU32(data, at: pos + 20))
            let uncompSize = Int(readU32(data, at: pos + 24))
            let nameLen = Int(readU16(data, at: pos + 28))
            let extraLen = Int(readU16(data, at: pos + 30))
            let commentLen = Int(readU16(data, at: pos + 32))
            let localOffset = Int(readU32(data, at: pos + 42))

            let nameData = data[pos+46 ..< pos+46+nameLen]
            let name = String(data: nameData, encoding: .utf8) ?? ""

            pos += 46 + nameLen + extraLen + commentLen

            let isDir = name.hasSuffix("/")

            guard localOffset + 30 <= data.count else { continue }
            let localNameLen = Int(readU16(data, at: localOffset + 26))
            let localExtraLen = Int(readU16(data, at: localOffset + 28))
            let dataStart = localOffset + 30 + localNameLen + localExtraLen

            guard dataStart + compSize <= data.count else { continue }
            let compData = data[dataStart ..< dataStart + compSize]

            let entryData: Data
            if isDir || uncompSize == 0 {
                entryData = Data()
            } else if method == 0 {
                entryData = Data(compData)
            } else if method == 8 {
                guard let decompressed = decompress(Data(compData), expectedSize: uncompSize) else { continue }
                entryData = decompressed
            } else {
                continue
            }

            entries.append(ZipEntry(name: name, isDirectory: isDir, data: entryData))
        }

        return entries
    }

    private static func readU16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readU32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset]) |
        (UInt32(data[offset + 1]) << 8) |
        (UInt32(data[offset + 2]) << 16) |
        (UInt32(data[offset + 3]) << 24)
    }

    private static func decompress(_ data: Data, expectedSize: Int) -> Data? {
        guard expectedSize > 0 else { return Data() }
        var decompressed = Data(count: expectedSize)
        let result = decompressed.withUnsafeMutableBytes { destPtr -> Int in
            data.withUnsafeBytes { srcPtr -> Int in
                compression_decode_buffer(
                    destPtr.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    expectedSize,
                    srcPtr.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    data.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard result > 0 else { return nil }
        decompressed.count = result
        return decompressed
    }
}
