//
//  ModelUseOffloadBridge+Media.swift
//  Psyche
//

import Foundation
import os.log
import UIKit
import UniformTypeIdentifiers

private let logger = AppLogger(category: "ModelUseOffload")

extension ModelUseOffloadBridge {
    // MARK: - Build Media Result

    /// Build the standard result dict from an LLMResponse that contains media attachments.
    static func buildMediaResult(
        response: LLMResponse,
        entry: ModelEntry,
        outputHostPath: String?,
        outputExt: String,
        imageEndpointUsed: ImageEndpointMode? = nil,
        callerSid: String?
    ) throws -> [String: Any] {
        let outputIsStructured = ["json", "yaml", "yml"].contains(outputExt)
        let outputIsMedia = Self.isMediaExtension(outputExt)

        var mediaFiles: [[String: Any]] = []
        let callerSid2 = callerSid ?? ""
        let attachDir: String
        if !callerSid2.isEmpty {
            attachDir = AIChatViewModel.psycheAttachmentsPersistentDir(for: callerSid2).path
        } else {
            attachDir = RootfsManager.shared.dataPath
                .appendingPathComponent("var/psyche/attachments").path
        }
        let modelSlug = entry.model.id.replacingOccurrences(of: "/", with: "_")
        let sessionShort = callerSid2
            .replacingOccurrences(of: "-", with: "")
            .prefix(8)
        let sessionTag = sessionShort.isEmpty ? "" : "\(sessionShort)-"
        let ts = Int(Date().timeIntervalSince1970)

        for (idx, attachment) in response.mediaAttachments.enumerated() {
            let nativeExt = Self.fileExtension(for: attachment.mimeType)

            let filePath: String
            if idx == 0, let outputHostPath, outputIsMedia {
                let dir = (outputHostPath as NSString).deletingLastPathComponent
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                filePath = outputHostPath
            } else if let outputHostPath, !outputIsStructured {
                let dir = (outputHostPath as NSString).deletingLastPathComponent
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                filePath = (dir as NSString).appendingPathComponent("model-use-\(sessionTag)\(modelSlug)-\(ts)-\(idx).\(nativeExt)")
            } else {
                try? FileManager.default.createDirectory(atPath: attachDir, withIntermediateDirectories: true)
                filePath = (attachDir as NSString).appendingPathComponent("model-use-\(sessionTag)\(modelSlug)-\(ts)-\(idx).\(nativeExt)")
            }

            let targetExt = (filePath as NSString).pathExtension.lowercased()
            let outputData = Self.convertMediaIfNeeded(
                data: attachment.data,
                sourceMime: attachment.mimeType,
                targetExtension: targetExt
            )

            try outputData.write(to: URL(fileURLWithPath: filePath))
            let linuxPath2 = Self.guestLogicalPath(forSavedFile: filePath, callerSid: callerSid2)
            mediaFiles.append([
                "type": attachment.type.rawValue,
                "mime_type": Self.mimeType(for: targetExt) ?? attachment.mimeType,
                "path": linuxPath2,
                "size": outputData.count,
            ])
            logger.info("🖼️ Saved \(attachment.type.rawValue) (\(outputData.count) bytes) → \(filePath)")
        }

        if let outputHostPath, outputIsStructured {
            try writeStructuredOutput(
                text: response.text, mediaFiles: mediaFiles,
                model: entry.model, usage: response.usage,
                path: outputHostPath, format: outputExt
            )
        } else if let outputHostPath, !outputIsMedia, !response.text.isEmpty {
            try writeOutputFile(text: response.text, path: outputHostPath)
        }

        var result: [String: Any] = [
            "model_id": entry.model.id,
            "model_name": entry.model.displayName,
            "output_text": response.text,
            "stop_reason": response.stopReason ?? "end_turn",
            "streamed": false,
            "output_file": outputHostPath.map { Self.toLinuxPath($0) } ?? NSNull(),
        ]
        if !mediaFiles.isEmpty {
            result["media_files"] = mediaFiles
        }
        if let usage = response.usage {
            result["usage"] = [
                "input_tokens": usage.inputTokens,
                "output_tokens": usage.outputTokens,
            ]
        }
        if let imageEndpointUsed {
            result["image_endpoint"] = imageEndpointUsed.rawValue
        }
        return result
    }

    // MARK: - Image URL Resolution

    /// Resolve an image URL from OpenAI-format content blocks.
    static func resolveImageURL(_ url: String, sessionId: String?) throws -> LLMMessage.ImageAttachment {
        if url.hasPrefix("data:") {
            let rest = url.dropFirst(5)
            guard let semiIdx = rest.firstIndex(of: ";"),
                  let commaIdx = rest.firstIndex(of: ",") else {
                throw ModelUseError.invalidInput("Malformed data: URL — expected `data:<mime>;base64,<...>`")
            }
            let mime = String(rest[rest.startIndex..<semiIdx])
            let b64 = String(rest[rest.index(after: commaIdx)...])
            guard let data = Data(base64Encoded: b64) else {
                throw ModelUseError.invalidInput("data: URL base64 payload failed to decode")
            }
            return LLMMessage.ImageAttachment(mimeType: mime, data: data)
        }

        if url.hasPrefix("psyche://") {
            guard let parsed = URL(string: url),
                  let resolved = AIChatViewModel.resolvePsycheURL(
                    parsed,
                    sessionId: sessionId,
                    allowActiveSessionFallback: false
                  ) else {
                throw ModelUseError.invalidInput("Could not resolve psyche:// URL '\(url)' — file not found in any session scope. Try /var/psyche/<scope>/<path> or file:///<host-path>.")
            }
            guard let data = FileManager.default.contents(atPath: resolved.path) else {
                throw ModelUseError.invalidInput("psyche:// URL '\(url)' resolved to \(resolved.path) but the file is unreadable")
            }
            let mime = Self.imageMimeForExtension(url)
            return LLMMessage.ImageAttachment(mimeType: mime, data: data)
        }

        if url.hasPrefix("/var/psyche/") {
            let stripped = String(url.dropFirst("/var/psyche/".count))
            let parts = stripped.split(separator: "/", maxSplits: 1).map(String.init)
            guard !parts.isEmpty, !parts[0].isEmpty else {
                throw ModelUseError.invalidInput("/var/psyche/ path must include a scope (attachments, workspace, shared, etc.): '\(url)'")
            }
            let scope = parts[0]
            let sub = parts.count > 1 ? parts[1] : ""
            let psycheURLStr = sub.isEmpty ? "psyche://\(scope)" : "psyche://\(scope)/\(sub)"
            guard let parsed = URL(string: psycheURLStr),
                  let resolved = AIChatViewModel.resolvePsycheURL(
                    parsed,
                    sessionId: sessionId,
                    allowActiveSessionFallback: false
                  ) else {
                throw ModelUseError.invalidInput("Could not resolve '\(url)' — file not found in scope '\(scope)'. Check the path and that the file exists.")
            }
            guard let data = FileManager.default.contents(atPath: resolved.path) else {
                throw ModelUseError.invalidInput("'\(url)' resolved to \(resolved.path) but the file is unreadable")
            }
            let mime = Self.imageMimeForExtension(url)
            return LLMMessage.ImageAttachment(mimeType: mime, data: data)
        }

        if url.hasPrefix("http://") || url.hasPrefix("https://") {
            throw ModelUseError.invalidInput("http(s):// image URLs are not supported by psyche-model-use. Download first with `shell_execute` (curl/wget) into /var/psyche/workspace/, then reference the local path.")
        }

        if url.hasPrefix("file://") {
            let filePath = String(url.dropFirst("file://".count))
            if let data = Self.readImageFile(linuxPath: filePath) {
                let mime = Self.imageMimeForExtension(filePath)
                return LLMMessage.ImageAttachment(mimeType: mime, data: data)
            }
            throw ModelUseError.invalidInput("Could not read file:// URL '\(url)' — file not found.")
        }

        if url.hasPrefix("/") {
            if let data = Self.readImageFile(linuxPath: url) {
                let mime = Self.imageMimeForExtension(url)
                return LLMMessage.ImageAttachment(mimeType: mime, data: data)
            }
            throw ModelUseError.invalidInput("Image file not found at '\(url)'. For psyche-scope files prefer /var/psyche/<scope>/<path> or psyche://<scope>/<path>.")
        }

        throw ModelUseError.invalidInput("Unsupported image_url '\(url)'. Use a data: URL, file:///host/path, /var/psyche/<scope>/<path>, or psyche://<scope>/<path>.")
    }

    /// Read a file given a Linux-side path.
    private static func readImageFile(linuxPath: String) -> Data? {
        let hostPath = RootfsManager.shared.dataPath.appendingPathComponent(linuxPath).path
        if let data = FileManager.default.contents(atPath: hostPath) {
            return data
        }
        if let data = FileManager.default.contents(atPath: linuxPath) {
            return data
        }
        return nil
    }

    /// Infer image MIME from a path/URL's extension.
    private static func imageMimeForExtension(_ path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "heic": return "image/heic"
        case "heif": return "image/heif"
        case "bmp": return "image/bmp"
        default: return "image/png"
        }
    }

    // MARK: - Output

    /// Convert a host filesystem path back to the Linux (shell) path. e.g. "/private/var/mobile/...
    static func toLinuxPath(_ hostPath: String) -> String {
        let dataPrefix = RootfsManager.shared.dataPath.path
        for prefix in [dataPrefix, "/private" + dataPrefix] {
            if hostPath.hasPrefix(prefix) {
                let relative = String(hostPath.dropFirst(prefix.count))
                return relative.hasPrefix("/") ? relative : "/" + relative
            }
        }
        if dataPrefix.hasPrefix("/private") {
            let shortPrefix = String(dataPrefix.dropFirst("/private".count))
            if hostPath.hasPrefix(shortPrefix) {
                let relative = String(hostPath.dropFirst(shortPrefix.count))
                return relative.hasPrefix("/") ? relative : "/" + relative
            }
        }
        return hostPath
    }

    /// Derive the guest (`/var/psyche/...`) path a just-saved media file is actually reachable at, from the
    /// REAL host `filePath` it was written to - so the response `media_files[].path` always matches where
    /// the bytes landed.
    static func guestLogicalPath(forSavedFile filePath: String, callerSid: String) -> String {
        let direct = toLinuxPath(filePath)
        if direct != filePath {
            return direct
        }

        if !callerSid.isEmpty {
            let mappings: [(persistDir: String, linuxDir: String)] = [
                (AIChatViewModel.psycheAttachmentsPersistentDir(for: callerSid).path,
                 AIChatViewModel.psycheAttachmentsLinuxDir),
                (AIChatViewModel.psycheWorkspacePersistentDir(for: callerSid).path,
                 AIChatViewModel.psycheWorkspaceLinuxDir),
                (AIChatViewModel.psycheOffloadsPersistentDir(for: callerSid).path,
                 AIChatViewModel.psycheOffloadsLinuxDir),
            ]
            for (persistDir, linuxDir) in mappings {
                for prefix in [persistDir, "/private" + persistDir] {
                    if filePath.hasPrefix(prefix + "/") {
                        let sub = String(filePath.dropFirst(prefix.count))
                        return linuxDir + sub
                    }
                    if filePath == prefix {
                        return linuxDir
                    }
                }
            }
        }

        return AIChatViewModel.psycheAttachmentsLinuxDir + "/" + (filePath as NSString).lastPathComponent
    }

    /// Strip MIME parameters (e.g. "audio/L16;codec=pcm;rate=24000" → "audio/L16").
    private static func baseMimeType(_ mimeType: String) -> String {
        if let semi = mimeType.firstIndex(of: ";") {
            return String(mimeType[..<semi]).trimmingCharacters(in: .whitespaces).lowercased()
        }
        return mimeType.lowercased()
    }

    static func fileExtension(for mimeType: String) -> String {
        switch baseMimeType(mimeType) {
        case "image/png": return "png"
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/webp": return "webp"
        case "image/gif": return "gif"
        case "audio/l16", "audio/pcm": return "wav"
        case "audio/wav", "audio/x-wav": return "wav"
        case "audio/mp3", "audio/mpeg": return "mp3"
        case "audio/aac", "audio/mp4": return "m4a"
        case "video/mp4": return "mp4"
        default: return "bin"
        }
    }

    /// Convert media data to match the target file extension if needed. e.g. model returns JPEG but
    /// --output asks for .png → re-encode as PNG via UIImage.
    static func convertMediaIfNeeded(data: Data, sourceMime: String, targetExtension: String) -> Data {
        let baseMime = baseMimeType(sourceMime)
        let sourceExt = fileExtension(for: sourceMime)
        guard !targetExtension.isEmpty, targetExtension != "bin",
              sourceExt != targetExtension else {
            if (baseMime == "audio/l16" || baseMime == "audio/pcm") && targetExtension == "wav" {
                return Self.wrapPCMAsWAV(pcmData: data, sourceMime: sourceMime)
            }
            return data
        }

        if baseMime.hasPrefix("image/") && isImageExtension(targetExtension) {
            guard let image = UIImage(data: data) else { return data }
            switch targetExtension {
            case "png":
                return image.pngData() ?? data
            case "jpg", "jpeg":
                return image.jpegData(compressionQuality: 0.92) ?? data
            default:
                return data
            }
        }

        if (baseMime == "audio/l16" || baseMime == "audio/pcm") && targetExtension == "wav" {
            return Self.wrapPCMAsWAV(pcmData: data, sourceMime: sourceMime)
        }

        return data
    }

    /// Wrap raw PCM data in a WAV (RIFF) container - 44-byte header + PCM payload.
    private static func wrapPCMAsWAV(pcmData: Data, sourceMime: String = "", sampleRate: Int = 24000, channels: Int = 1, bitsPerSample: Int = 16) -> Data {
        var rate = sampleRate
        if sourceMime.contains("rate=") {
            let parts = sourceMime.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            for part in parts {
                if part.lowercased().hasPrefix("rate="), let r = Int(part.dropFirst(5)) {
                    rate = r
                }
            }
        }
        return Self._buildWAV(pcmData: pcmData, sampleRate: rate, channels: channels, bitsPerSample: bitsPerSample)
    }

    private static func _buildWAV(pcmData: Data, sampleRate: Int, channels: Int, bitsPerSample: Int) -> Data {
        let byteRate = sampleRate * channels * (bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = pcmData.count
        let chunkSize = 36 + dataSize

        var header = Data(capacity: 44)
        func appendUInt32LE(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) } }
        func appendUInt16LE(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) } }

        header.append(contentsOf: [0x52, 0x49, 0x46, 0x46])
        appendUInt32LE(UInt32(chunkSize))
        header.append(contentsOf: [0x57, 0x41, 0x56, 0x45])
        header.append(contentsOf: [0x66, 0x6D, 0x74, 0x20])
        appendUInt32LE(16)
        appendUInt16LE(1)
        appendUInt16LE(UInt16(channels))
        appendUInt32LE(UInt32(sampleRate))
        appendUInt32LE(UInt32(byteRate))
        appendUInt16LE(UInt16(blockAlign))
        appendUInt16LE(UInt16(bitsPerSample))
        header.append(contentsOf: [0x64, 0x61, 0x74, 0x61])
        appendUInt32LE(UInt32(dataSize))

        return header + pcmData
    }

    static func isImageExtension(_ ext: String) -> Bool {
        ["png", "jpg", "jpeg", "webp", "gif", "heic"].contains(ext)
    }

    /// Map file extension → MIME type (inverse of fileExtension(for:)).
    static func mimeType(for ext: String) -> String? {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "wav": return "audio/wav"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "mp4": return "video/mp4"
        default: return nil
        }
    }

    static func isMediaExtension(_ ext: String) -> Bool {
        isImageExtension(ext) || isAudioExtension(ext) || isVideoExtension(ext)
    }

    static func isAudioExtension(_ ext: String) -> Bool {
        ["wav", "mp3", "m4a", "aac", "ogg", "flac"].contains(ext)
    }

    static func isVideoExtension(_ ext: String) -> Bool {
        ["mp4", "mov", "webm", "mkv"].contains(ext)
    }

    static func modalityList(_ modalities: ModelModality) -> [String] {
        var list: [String] = []
        if modalities.contains(.textInput)   { list.append("text_input") }
        if modalities.contains(.textOutput)  { list.append("text_output") }
        if modalities.contains(.imageInput)  { list.append("image_input") }
        if modalities.contains(.pdfInput)    { list.append("pdf_input") }
        if modalities.contains(.audioInput)  { list.append("audio_input") }
        if modalities.contains(.videoInput)  { list.append("video_input") }
        if modalities.contains(.imageOutput) { list.append("image_output") }
        if modalities.contains(.audioOutput) { list.append("audio_output") }
        if modalities.contains(.videoOutput) { list.append("video_output") }
        return list
    }

    /// Write structured output (JSON or YAML) containing text + media file references.
    static func writeStructuredOutput(text: String,
                                               mediaFiles: [[String: Any]],
                                               model: LLMModel,
                                               usage: LLMUsage?,
                                               path: String,
                                               format: String) throws {
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        var output: [String: Any] = [
            "model_id": model.id,
            "timestamp": ISO8601DateFormatter().string(from: Date()),
        ]
        if !text.isEmpty { output["content"] = text }
        if !mediaFiles.isEmpty { output["media_files"] = mediaFiles }
        if let usage {
            output["usage"] = [
                "input_tokens": usage.inputTokens,
                "output_tokens": usage.outputTokens,
            ]
        }

        if format == "yaml" || format == "yml" {
            var lines: [String] = []
            for (key, value) in output.sorted(by: { $0.key < $1.key }) {
                if let str = value as? String {
                    lines.append("\(key): \"\(str.replacingOccurrences(of: "\"", with: "\\\""))\"")
                } else if let num = value as? Int {
                    lines.append("\(key): \(num)")
                } else if let arr = value as? [[String: Any]] {
                    lines.append("\(key):")
                    for item in arr {
                        var first = true
                        for (k, v) in item.sorted(by: { $0.key < $1.key }) {
                            let prefix = first ? "  - " : "    "
                            first = false
                            lines.append("\(prefix)\(k): \(v)")
                        }
                    }
                } else if let dict = value as? [String: Any] {
                    lines.append("\(key):")
                    for (k, v) in dict.sorted(by: { $0.key < $1.key }) {
                        lines.append("  \(k): \(v)")
                    }
                } else {
                    lines.append("\(key): \(value)")
                }
            }
            let yaml = lines.joined(separator: "\n") + "\n"
            try yaml.write(toFile: path, atomically: true, encoding: .utf8)
        } else {
            let data = try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: path))
        }
    }

    static func writeOutputFile(text: String, path: String) throws {
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "json" {
            let output: [String: Any] = [
                "content": text,
                "type": "text",
                "timestamp": ISO8601DateFormatter().string(from: Date()),
            ]
            let data = try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: path))
        } else {
            try text.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}

// MARK: - Errors

enum ModelUseError: LocalizedError {
    case modelNotFound(String)
    case invalidInput(String)
    case modalityNotSupported(model: String, required: String, supported: [String])

    var errorDescription: String? {
        switch self {
        case .modelNotFound(let id):
            return "Model '\(id)' not found. Use 'psyche-model-use list' to see available models."
        case .invalidInput(let msg):
            return msg
        case .modalityNotSupported(let model, let required, let supported):
            return "Model '\(model)' does not support \(required). Supported modalities: \(supported.joined(separator: ", ")). Use 'psyche-model-use list' to find a model with the required capability."
        }
    }
}
