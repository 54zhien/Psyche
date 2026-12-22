//
//  AIChatViewModel+AutoPlayAudio.swift
//  Psyche
//

import AVFoundation
import Combine
import CryptoKit
import Foundation
import ImageIO
import SQLite3
import UIKit
import os.log

private let logger = AppLogger(category: "AIChatVM")

extension AIChatViewModel {
    // MARK: - Auto-Play Audio

    /// Regex to find Markdown image syntax with audio extensions and ?
    private static let autoPlayAudioPattern: NSRegularExpression? = {
        try? NSRegularExpression(
            pattern: #"!\[[^\]]*\]\(([^)]+\.(?:mp3|m4a|wav|aac|ogg|flac)\?[^)]*auto_play=(?:true|1)[^)]*)\)"#,
            options: .caseInsensitive
        )
    }()

    /// Scan assistant text for audio URLs with ?
    static func triggerAutoPlayAudio(in text: String) {
        guard !text.isEmpty, let regex = autoPlayAudioPattern else { return }
        let range = NSRange(text.startIndex..., in: text)
        let matches = regex.matches(in: text, range: range)
        guard let firstMatch = matches.first, firstMatch.numberOfRanges >= 2,
              let urlRange = Range(firstMatch.range(at: 1), in: text) else { return }
        let rawURL = String(text[urlRange])

        guard let url = URL(string: rawURL),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        components.queryItems = nil
        guard let cleanURL = components.url else { return }

        let fileURL: URL?
        if cleanURL.scheme == "psyche" {
            fileURL = resolvePsycheFileURLForAutoPlay(url: cleanURL)
        } else {
            fileURL = cleanURL
        }

        guard let resolved = fileURL else {
            logger.warning("⏵ auto_play: could not resolve URL \(rawURL)")
            return
        }

        logger.info("⏵ auto_play: triggering playback for \(resolved.lastPathComponent)")
        GlobalAudioPlayer.shared.play(url: resolved)
    }

    /// Resolve psyche:// URL to local file URL (standalone, no UI dependency).
    private static func resolvePsycheFileURLForAutoPlay(url: URL) -> URL? {
        guard url.scheme == "psyche", let host = url.host else { return nil }
        let subPaths = PsycheURLPathDecoding.subPathCandidates(for: url)
        let fm = FileManager.default

        let globalDirs = ["memory", "skills", "shared"]
        if globalDirs.contains(host) {
            let library = fm.urls(for: .libraryDirectory, in: .userDomainMask).first!
            for subPath in subPaths {
                let globalURL = library.appendingPathComponent("PsycheChat/\(host)", isDirectory: true)
                    .appendingPathComponent(subPath)
                if fm.fileExists(atPath: globalURL.path) { return globalURL }
            }
        }

        if let sid = activeSessionId {
            for subPath in subPaths {
                let persistURL = psychePersistentBase
                    .appendingPathComponent(sid, isDirectory: true)
                    .appendingPathComponent(host, isDirectory: true)
                    .appendingPathComponent(subPath)
                if fm.fileExists(atPath: persistURL.path) { return persistURL }
            }
        }

        if globalDirs.contains(host) {
            let dataPath = RootfsManager.shared.dataPath
            for subPath in subPaths {
                let linuxPath = "/var/psyche/\(host)/\(subPath)"
                let hostPath = dataPath.appendingPathComponent(linuxPath.hasPrefix("/") ? String(linuxPath.dropFirst()) : linuxPath)
                if fm.fileExists(atPath: hostPath.path) { return hostPath }
            }
        }

        return nil
    }

    /// Detect image MIME type from magic bytes; defaults to image/jpeg.
    static func detectImageMime(_ data: Data) -> String {
        guard data.count >= 4 else { return "image/jpeg" }
        let b = [UInt8](data.prefix(4))
        if b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47 { return "image/png" }
        if b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x38 { return "image/gif" }
        if b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 { return "image/webp" }
        return "image/jpeg"
    }
}
