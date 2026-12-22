//
//  BotAPIImageStaging.swift
//  Psyche
//

import Foundation

enum BotAPIImageStagingError: Error, Equatable, Sendable, CustomStringConvertible {
    case empty
    case invalidBase64
    case invalidMimeType
    case tooLarge
    case writeFailed

    var description: String {
        switch self {
        case .empty:
            return "empty image data"
        case .invalidBase64:
            return "invalid base64 image data"
        case .invalidMimeType:
            return "unsupported or mismatched image MIME type"
        case .tooLarge:
            return "image data exceeds maximum size"
        case .writeFailed:
            return "failed to write image to staging directory"
        }
    }
}

enum BotAPIImageStaging {
    /// Hard cap on the decoded image size (10 MiB).
    static let maxBytes = 10 * 1024 * 1024

    /// Stable app-owned directory the staged files live in.
    static var stagingDirectoryURL: URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        return base
            .appendingPathComponent("Psyche", isDirectory: true)
            .appendingPathComponent("bots", isDirectory: true)
            .appendingPathComponent("api", isDirectory: true)
            .appendingPathComponent("media", isDirectory: true)
    }

    /// Decode, validate, and atomically write the image to the staging directory.
    static func stage(_ image: BotAPIImageInput, botId: String) -> Result<URL, BotAPIImageStagingError> {
        _ = botId

        let stripped = image.base64
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        guard !stripped.isEmpty else { return .failure(.empty) }

        let mime = image.mimeType
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let fileExtension = fileExtension(forMimeType: mime) else {
            return .failure(.invalidMimeType)
        }

        guard stripped.count % 4 == 0,
              stripped.range(of: "^[A-Za-z0-9+/]+={0,2}$", options: .regularExpression) != nil,
              let data = Data(base64Encoded: stripped),
              !data.isEmpty else {
            return .failure(.invalidBase64)
        }

        guard data.count <= maxBytes else { return .failure(.tooLarge) }
        guard matchesMagic(data, mime: mime) else { return .failure(.invalidMimeType) }

        let fm = FileManager.default
        let directory = stagingDirectoryURL
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return .failure(.writeFailed)
        }

        let url = directory.appendingPathComponent(
            "\(UUID().uuidString).\(fileExtension)",
            isDirectory: false
        )
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            try? fm.removeItem(at: url)
            return .failure(.writeFailed)
        }
        return .success(url)
    }

    /// Delete a staged file.
    static func cleanup(_ url: URL) {
        let fm = FileManager.default
        let directory = stagingDirectoryURL.standardizedFileURL.resolvingSymlinksInPath()
        let target = url.standardizedFileURL.resolvingSymlinksInPath()

        guard target.pathComponents.count == directory.pathComponents.count + 1,
              target.deletingLastPathComponent().path == directory.path else {
            return
        }
        guard let values = try? target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true,
              values.isSymbolicLink != true else {
            return
        }
        try? fm.removeItem(at: target)
    }

    // MARK: - Validation helpers

    private static func fileExtension(forMimeType mime: String) -> String? {
        switch mime {
        case "image/png":
            return "png"
        case "image/jpeg", "image/jpg":
            return "jpg"
        case "image/webp":
            return "webp"
        case "image/gif":
            return "gif"
        default:
            return nil
        }
    }

    private static func matchesMagic(_ data: Data, mime: String) -> Bool {
        let bytes = [UInt8](data.prefix(12))
        switch mime {
        case "image/png":
            let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
            return bytes.count >= signature.count && Array(bytes.prefix(signature.count)) == signature
        case "image/jpeg", "image/jpg":
            return bytes.count >= 3
                && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF
        case "image/webp":
            return bytes.count >= 12
                && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46
                && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50
        case "image/gif":
            guard bytes.count >= 6 else { return false }
            let header = String(bytes: bytes.prefix(6), encoding: .ascii)
            return header == "GIF87a" || header == "GIF89a"
        default:
            return false
        }
    }
}
