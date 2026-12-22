import Foundation
import ImageIO
import UIKit

private let logger = AppLogger(category: "AIChatVM")

// MARK: - Context Window Offloading

extension AIChatViewModel {

    // MARK: - Context Window Offloading

    /// Marker that opens every offload stub written into `agentHistory`.
    nonisolated static let offloadedStubPrefix = "[CONTEXT OFFLOADED]"

    /// format.
    nonisolated static let offloadedStubNoticeTag = "[Psyche System Notice]"

    /// Envelope opener for the current stub format.
    nonisolated static let offloadedStubEnvelope = "<system-reminder>"

    /// True when `value` is an offload placeholder in EITHER format.
    nonisolated static func isOffloadedStub(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix(offloadedStubPrefix) { return true }
        return trimmed.hasPrefix(offloadedStubEnvelope)
            && trimmed.contains(offloadedStubNoticeTag)
    }

    /// The pruned-argument notice handed to the model in place of a `file_write` / `file_edit` payload that
    /// was moved to disk.
    nonisolated static func offloadedStubNotice(tokens: Int, bytes: Int, linuxPath: String) -> String {
        """
        \(offloadedStubEnvelope)
        \(offloadedStubNoticeTag) The original content (~\(tokens) tokens, \(bytes) bytes) \
        of this tool argument has been pruned to save context and offloaded to: \(linuxPath)

        CRITICAL: This is a placeholder notice, NOT actual file content. NEVER pass this \
        placeholder or reuse it in subsequent file_write or file_edit calls. If you need the \
        original content, call file_read on the offloaded path first.
        </system-reminder>
        """
    }

    /// Save context content to disk for later retrieval via file_read.
    private nonisolated static func shortToolId(_ toolId: String) -> String {
        String(toolId.suffix(12))
    }

    func offloadContextContent(_ content: String, toolId: String, toolName: String, ext: String = "txt") -> String {
        let fm = FileManager.default
        let sid = sessionId ?? "unknown"
        let persistDir = Self.psycheOffloadsPersistentDir(for: sid)
            .appendingPathComponent("tools", isDirectory: true)
        try? fm.createDirectory(at: persistDir, withIntermediateDirectories: true)

        let sanitizedName = toolName.isEmpty ? "tool" : toolName.replacingOccurrences(of: "/", with: "_")
        let shortId = Self.shortToolId(toolId)
        let fileName = "\(sanitizedName)_\(shortId).\(ext)"
        let persistPath = persistDir.appendingPathComponent(fileName)
        try? content.write(to: persistPath, atomically: true, encoding: .utf8)

        return "\(Self.psycheOffloadsLinuxDir)/tools/\(fileName)"
    }

    /// Save context image data to disk for later retrieval.
    private func offloadContextImage(_ data: Data, toolId: String, mimeType: String) -> String {
        let fm = FileManager.default
        let sid = sessionId ?? "unknown"
        let persistDir = Self.psycheOffloadsPersistentDir(for: sid)
            .appendingPathComponent("tools", isDirectory: true)
        try? fm.createDirectory(at: persistDir, withIntermediateDirectories: true)

        let ext: String
        switch mimeType {
        case "image/png": ext = "png"
        case "image/jpeg": ext = "jpg"
        case "image/gif": ext = "gif"
        case "image/webp": ext = "webp"
        default: ext = "bin"
        }

        let shortId = Self.shortToolId(toolId)
        let fileName = "image_\(shortId).\(ext)"
        let persistPath = persistDir.appendingPathComponent(fileName)
        try? data.write(to: persistPath)

        return "\(Self.psycheOffloadsLinuxDir)/tools/\(fileName)"
    }

    /// Decode the pixel dimensions of an image blob without fully decoding it.
    private static func imagePixelSize(_ data: Data) -> (Int, Int)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB]
        return f
    }()

    /// Build the text placeholder that replaces an image omitted from the sent context.
    static func imagePlaceholderText(
        data: Data,
        originalPath: String?,
        snapshotPath: String?
    ) -> String {
        let size = byteFormatter.string(fromByteCount: Int64(data.count))
        let dims: String
        if let (w, h) = imagePixelSize(data) { dims = "\(w)×\(h), \(size)" }
        else { dims = size }

        switch (originalPath, snapshotPath) {
        case let (orig?, snap?):
            return "[image omitted to save context — \(dims) — original: \(orig); snapshot: \(snap), use read_image on snapshot if original is unavailable]"
        case let (orig?, nil):
            return "[image omitted to save context — \(dims) — original: \(orig), use read_image to view again]"
        case let (nil, snap?):
            return "[image omitted to save context — \(dims) — saved to \(snap), use read_image to view again]"
        case (nil, nil):
            return "[image omitted to save context — \(dims)]"
        }
    }

    /// Decide whether a file path (Linux view) or psyche:// URL is backed by persistent session storage
    /// under `/var/psyche/*`.
    private static func isPersistentPsychePath(_ path: String) -> Bool {
        if path.hasPrefix("/var/psyche/workspace/") { return true }
        if path.hasPrefix("/var/psyche/browser/") { return true }
        if path.hasPrefix("/var/psyche/attachments/") { return true }
        if path.hasPrefix("/var/psyche/offloads/") { return true }
        if path.hasPrefix("psyche://workspace/") { return true }
        if path.hasPrefix("psyche://browser/") { return true }
        if path.hasPrefix("psyche://attachments/") { return true }
        if path.hasPrefix("psyche://offloads/") { return true }
        return false
    }

    /// GH#343.
    nonisolated static func isOffloadStorePath(_ path: String) -> Bool {
        let p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return p.hasPrefix("/var/psyche/offloads/") || p.hasPrefix("psyche://offloads/")
    }

    /// Extract the original accessible path of an image produced by a known tool, so the placeholder can
    /// reference it as a semantic hint (and, when the path is persistent, skip writing a snapshot copy).
    private static func originalImagePath(
        toolName: String,
        input: [String: Any]?,
        content: String
    ) -> String? {
        if toolName == "read_image", let path = input?["path"] as? String, !path.isEmpty {
            return path
        }
        if toolName == "browser_use" || toolName.isEmpty {
            if let urlRange = content.range(of: #"psyche://\S+"#, options: .regularExpression) {
                return String(content[urlRange])
            }
        }
        return nil
    }

    /// Trim old images from `agentHistory` so at most `kImageContextKeepCount` images remain in the context
    /// sent to the model.
    func trimOldImagesFromHistory() {
        let keep = Self.kImageContextKeepCount

        var toolCallById: [String: (name: String, input: [String: Any])] = [:]
        var totalImages = 0
        for msg in agentHistory {
            for part in msg.parts {
                switch part {
                case .toolUse(let id, let name, let input, _):
                    toolCallById[id] = (name: name, input: input)
                case .toolResult(_, _, _, _, let imgData, _, _, _, _):
                    if imgData != nil { totalImages += 1 }
                case .imageData:
                    totalImages += 1
                default:
                    break
                }
            }
        }
        guard totalImages > keep else { return }

        let evictCount = totalImages - keep
        var evicted = 0
        var snapshotsWritten = 0

        for mi in agentHistory.indices {
            if evicted >= evictCount { break }
            let parts = agentHistory[mi].parts
            var newParts = parts
            var mutated = false

            for pi in parts.indices {
                if evicted >= evictCount { break }
                switch parts[pi] {
                case .toolResult(let id, let name, let content, let isError, let imgData, let mime, let pageURL, _, let isReadback):
                    guard let data = imgData else { continue }

                    let call = toolCallById[id]
                    let effectiveName = !name.isEmpty ? name : (call?.name ?? "")
                    let originalPath = Self.originalImagePath(
                        toolName: effectiveName,
                        input: call?.input,
                        content: content
                    )

                    let snapshotPath: String?
                    if let op = originalPath, Self.isPersistentPsychePath(op) {
                        snapshotPath = nil
                    } else {
                        snapshotPath = offloadContextImage(data, toolId: id, mimeType: mime ?? "image/jpeg")
                        snapshotsWritten += 1
                    }

                    let placeholder = Self.imagePlaceholderText(
                        data: data,
                        originalPath: originalPath,
                        snapshotPath: snapshotPath
                    )
                    let newContent = content.isEmpty ? placeholder : "\(content)\n\n\(placeholder)"
                    newParts[pi] = .toolResult(
                        id: id, name: name, content: newContent,
                        isError: isError, imageData: nil, imageMimeType: nil, pageURL: pageURL,
                        imageLinuxPath: nil, isOffloadReadback: isReadback
                    )
                    mutated = true
                    evicted += 1

                case .imageData(let data, let mime, _):
                    let synthId = "img-\(sessionId ?? "s")-\(mi)-\(pi)"
                    let snap = offloadContextImage(data, toolId: synthId, mimeType: mime)
                    snapshotsWritten += 1
                    let placeholder = Self.imagePlaceholderText(
                        data: data, originalPath: nil, snapshotPath: snap
                    )
                    newParts[pi] = .text(placeholder)
                    mutated = true
                    evicted += 1

                default:
                    break
                }
            }

            if mutated {
                agentHistory[mi].parts = newParts
            }
        }

        if evicted > 0 {
            logger.info("🖼️ Context image trim: evicted \(evicted) old image(s) (snapshots: \(snapshotsWritten)), kept last \(keep) (total was \(totalImages))")
        }
    }

    /// Check if context is approaching the model's window limit and offload old tool content.
    func estimateContextTokens(_ caller: String = #function) -> Int {
        var totalChars = 0
        var imageTokens = 0
        let slice = effectiveAgentHistory()
        var perMsg: [String] = []
        var biggest: [(kind: String, chars: Int, msgIdx: Int)] = []
        for (idx, msg) in slice.enumerated() {
            var msgChars = 0
            var msgImgTok = 0
            var partTags: [String] = []
            for part in msg.parts {
                var partChars = 0
                var partKind = ""
                switch part {
                case .text(let t):
                    partChars = t.count
                    let isSummary = t.contains("<context-summary>")
                    partKind = isSummary ? "SUMMARY" : "text"
                case .toolUse(_, let name, let input, _):
                    if let data = try? JSONSerialization.data(withJSONObject: input) {
                        partChars = data.count
                    }
                    partKind = "tu:\(name)"
                case .toolResult(_, _, let content, _, let imgData, _, _, _, _):
                    partChars = content.count
                    if let imgData = imgData {
                        let it = BPETokenizer.shared.countImageTokens(imgData)
                        imageTokens += it
                        msgImgTok += it
                    }
                    partKind = "tr"
                case .imageData(let data, _, _):
                    let it = BPETokenizer.shared.countImageTokens(data)
                    imageTokens += it
                    msgImgTok += it
                    partKind = "img"
                }
                msgChars += partChars
                totalChars += partChars
                partTags.append("\(partKind)=\(partChars)c")
                if partChars >= 2000 {
                    biggest.append((partKind, partChars, idx))
                }
            }
            let msgTok = Int(Double(msgChars) / 3.5) + msgImgTok
            let dbId = msg.dbMessageId?.prefix(8) ?? "----"
            perMsg.append("[\(idx) \(msg.role.rawValue) db=\(dbId) ~\(msgTok)tok | \(partTags.joined(separator: ","))]")
        }
        let totalTokens = Int(Double(totalChars) / 3.5) + imageTokens
        biggest.sort { $0.chars > $1.chars }
        let top = biggest.prefix(5).map { "[\($0.msgIdx)\($0.kind)=\($0.chars)c]" }.joined(separator: " ")
        logger.verbose("[CompactDiag] estimate caller=\(caller) slice=\(slice.count) total=\(totalTokens)tok (\(totalChars)chars+\(imageTokens)imgTok) bigParts(≥2kc): \(top)")
        logger.verbose("[CompactDiag] estimate perMsg: \(perMsg.joined(separator: " "))")
        return totalTokens
    }

    /// `force`: When true, skip the threshold check and offload all eligible candidates regardless of
    /// current context usage.
    func offloadContextIfNeeded(model: LLMModel, lastContextTokens: Int, force: Bool = false) {
        let resolved = resolvedContextWindow(for: model)
        let contextWindow = resolved.window
        let policy = ContextPolicy(contextWindow: contextWindow, isUserCap: resolved.isUserCap)

        if !force && policy.offloadThreshold == 0 {
            logger.debug("Context offload: disabled for window \(contextWindow) tokens")
            return
        }

        let offloadStart = CFAbsoluteTimeGetCurrent()

        var effectiveTokens = lastContextTokens
        if lastContextTokens == 0 {
            effectiveTokens = measureOutboundContextTokens()
            if !force {
                if effectiveTokens < policy.offloadThreshold {
                    let remaining = contextWindow - effectiveTokens
                    logger.debug("Context offload: skipped (estimate \(effectiveTokens)/\(contextWindow), remaining ~\(remaining) tokens)")
                    return
                }
            }
            logger.info("Context offload: no API baseline — using outbound measurement: ~\(effectiveTokens) tokens")
        }

        let pct = Int(Double(effectiveTokens) / Double(contextWindow) * 100)

        if !force {
            guard effectiveTokens >= policy.offloadThreshold else {
                let remaining = contextWindow - effectiveTokens
                logger.debug("Context offload: below threshold — \(effectiveTokens)/\(contextWindow) (\(pct)%), remaining ~\(remaining) tokens")
                return
            }
        }

        let targetTokens = force ? 0 : policy.offloadTarget
        let beforeTokens = effectiveTokens
        var currentTokens = effectiveTokens

        let source = force ? "post-compact" : (lastContextTokens > 0 ? "API" : "estimate")
        let remaining = contextWindow - beforeTokens
        logger.info("━━━ Context Offload Triggered ━━━")
        logger.info("  Model: \(model.id) (window: \(contextWindow) tokens)")
        logger.info("  Before: \(beforeTokens) tokens (\(pct)% of window, ~\(remaining) remaining) [source: \(source)]")
        if force {
            logger.info("  Mode: FORCE (post-compact) — offloading all eligible candidates")
        } else {
            logger.info("  Threshold: \(policy.offloadThreshold) — Target: \(targetTokens)")
            logger.info("  Need to free: ~\(beforeTokens - targetTokens) tokens")
        }
        logger.info("  Agent history: \(self.agentHistory.count) messages")

        let protectedCount = min(4, agentHistory.count)
        let scanStart = min(offloadScanStartIndex(), agentHistory.count - protectedCount)
        let candidateRange = scanStart..<(agentHistory.count - protectedCount)
        logger.info("  Scanning messages \(candidateRange.lowerBound)..<\(candidateRange.upperBound) (last \(protectedCount) protected, \(scanStart) before the compaction anchor skipped)")

        struct OffloadCandidate {
            let msgIdx: Int
            let partIdx: Int
            let tokens: Int
            let bytes: Int
            let toolId: String
            let toolName: String
            let cacheKey: String
        }
        let cache = offloadScanCache
        cache.beginScan()
        let calibrationRatio = contextCalibrationRatio(for: model.id)

        var candidates: [OffloadCandidate] = []
        var skippedAlreadyOffloaded = 0
        var skippedTooSmall = 0
        /// Parts skipped because they are the offloader's own output read back in.
        var skippedOffloadReadback = 0
        /// a matching tool_result anywhere in history - i.e. calls that have demonstrably finished.
        var skippedUnanswered = 0
        var answeredToolUseIds: Set<String> = []
        let warmUp = offloadWarmUpScanPlan()
        let warmUpIndices = warmUp.indices.filter { $0 < scanStart }
        let answeredFrom = min(warmUpIndices.first ?? scanStart, scanStart)
        for msg in agentHistory[answeredFrom...] {
            for part in msg.parts {
                if case .toolResult(let id, _, _, _, _, _, _, _, _) = part {
                    answeredToolUseIds.insert(id)
                }
            }
        }

        if !warmUpIndices.isEmpty {
            logger.info("  Warm-up before the anchor: scanning \(warmUpIndices.count) sent message(s) (\(warmUp.prunedToolIds.count) pruned tool id(s) skipped)")
        }
        for msgIdx in warmUpIndices + Array(candidateRange) {
            let msg = agentHistory[msgIdx]
            let inWarmUp = msgIdx < scanStart
            for (partIdx, part) in msg.parts.enumerated() {
                if inWarmUp {
                    switch part {
                    case .toolResult(let id, _, _, _, _, _, _, _, _), .toolUse(let id, _, _, _):
                        if warmUp.prunedToolIds.contains(id) { continue }
                    default: break
                    }
                }
                switch part {
                case .toolResult(let id, let name, let content, _, let imgData, _, _, _, let isReadback):
                    let key = "r:\(id)"
                    let fp = OffloadScanCache.fingerprint(content: content, extraBytes: imgData?.count ?? 0,
                                                          flag: isReadback)
                    if let hit = cache.lookup(key, fingerprint: fp) {
                        switch hit.verdict {
                        case .readback: skippedOffloadReadback += 1
                        case .alreadyOffloaded: skippedAlreadyOffloaded += 1
                        case .tooSmall: skippedTooSmall += 1
                        case .candidate:
                            candidates.append(OffloadCandidate(msgIdx: msgIdx, partIdx: partIdx, tokens: hit.tokens, bytes: hit.bytes, toolId: id, toolName: name, cacheKey: key))
                        }
                        continue
                    }
                    if isReadback {
                        skippedOffloadReadback += 1
                        cache.store(key, fingerprint: fp, verdict: .readback)
                        continue
                    }
                    if Self.isOffloadedStub(content) {
                        skippedAlreadyOffloaded += 1
                        cache.store(key, fingerprint: fp, verdict: .alreadyOffloaded)
                        continue
                    }
                    let hasLargeContent = content.count > 500
                    let hasLargeImage = (imgData?.count ?? 0) > 1024
                    guard hasLargeContent || hasLargeImage else {
                        skippedTooSmall += 1
                        cache.store(key, fingerprint: fp, verdict: .tooSmall)
                        continue
                    }

                    let bytes = content.utf8.count + (imgData?.count ?? 0)
                    let tokens = ContextSizeMeter.estimateTokens(part)
                    cache.store(key, fingerprint: fp, verdict: .candidate, bytes: bytes, tokens: tokens)
                    candidates.append(OffloadCandidate(msgIdx: msgIdx, partIdx: partIdx, tokens: tokens, bytes: bytes, toolId: id, toolName: name, cacheKey: key))

                case .toolUse(let id, let name, let input, let isOffloadedArgument):
                    guard name == "file_write" || name == "file_edit" else { continue }

                    guard answeredToolUseIds.contains(id) else {
                        skippedUnanswered += 1
                        continue
                    }

                    let argument = input["content"] as? String
                    let key = "u:\(id)"
                    let fp = OffloadScanCache.fingerprint(content: argument ?? "", extraBytes: 0,
                                                          flag: isOffloadedArgument)
                    if let hit = cache.lookup(key, fingerprint: fp) {
                        switch hit.verdict {
                        case .alreadyOffloaded: skippedAlreadyOffloaded += 1
                        case .readback, .tooSmall: skippedTooSmall += 1
                        case .candidate:
                            candidates.append(OffloadCandidate(msgIdx: msgIdx, partIdx: partIdx, tokens: hit.tokens, bytes: hit.bytes, toolId: id, toolName: name, cacheKey: key))
                        }
                        continue
                    }

                    if isOffloadedArgument {
                        skippedAlreadyOffloaded += 1
                        cache.store(key, fingerprint: fp, verdict: .alreadyOffloaded)
                        continue
                    }
                    if let content = argument, Self.isOffloadedStub(content) {
                        skippedAlreadyOffloaded += 1
                        cache.store(key, fingerprint: fp, verdict: .alreadyOffloaded)
                        continue
                    }

                    if let content = argument, content.count > 500 {
                        let bytes = content.utf8.count
                        let tokens = ContextSizeMeter.estimateTokens(part)
                        cache.store(key, fingerprint: fp, verdict: .candidate, bytes: bytes, tokens: tokens)
                        candidates.append(OffloadCandidate(msgIdx: msgIdx, partIdx: partIdx, tokens: tokens, bytes: bytes, toolId: id, toolName: name, cacheKey: key))
                    } else {
                        cache.store(key, fingerprint: fp, verdict: .tooSmall)
                    }

                case .imageData(let data, _, _):
                    guard data.count > 1024 else {
                        skippedTooSmall += 1
                        continue
                    }
                    let key = "i:\(msg.dbMessageId ?? "idx\(msgIdx)"):\(partIdx)"
                    let fp = OffloadScanCache.fingerprint(data: data)
                    let tokens: Int
                    if let hit = cache.lookup(key, fingerprint: fp) {
                        tokens = hit.tokens
                    } else {
                        tokens = ContextSizeMeter.estimateTokens(part)
                        cache.store(key, fingerprint: fp, verdict: .candidate, bytes: data.count, tokens: tokens)
                    }
                    candidates.append(OffloadCandidate(msgIdx: msgIdx, partIdx: partIdx, tokens: tokens, bytes: data.count, toolId: "img\(msgIdx)_\(partIdx)", toolName: "image", cacheKey: key))

                case .text:
                    continue
                }
            }
        }

        candidates.sort { $0.tokens > $1.tokens }
        cache.endScan()

        let totalCandidateTokens = candidates.reduce(0) { $0 + $1.tokens }
        logger.info("  Candidates: \(candidates.count) parts (~\(totalCandidateTokens) est. tokens) — scan cache hits=\(cache.hits) misses=\(cache.misses) entries=\(cache.count)")
        logger.info("  Skipped: \(skippedAlreadyOffloaded) already offloaded, \(skippedOffloadReadback) offload readback, \(skippedTooSmall) too small, \(skippedUnanswered) unanswered tool calls")
        if !candidates.isEmpty {
            let top = candidates.prefix(5)
            for (i, c) in top.enumerated() {
                logger.info("  Candidate #\(i + 1): [\(c.toolName)] id:\(c.toolId.prefix(8)) msg[\(c.msgIdx)] ~\(c.tokens) est. tokens (\(c.bytes) bytes)")
            }
            if candidates.count > 5 {
                logger.info("  ... and \(candidates.count - 5) more candidates")
            }
        }

        var offloadedCount = 0
        var freedTokens = 0

        let offloadBudget: CFAbsoluteTime = 0.3
        var stoppedByBudget = false
        for candidate in candidates {
            guard currentTokens > targetTokens else { break }
            if offloadedCount > 0, CFAbsoluteTimeGetCurrent() - offloadStart > offloadBudget {
                stoppedByBudget = true
                break
            }

            let part = agentHistory[candidate.msgIdx].parts[candidate.partIdx]
            let candidateTokens = ContextSizeMeter.calibrated(candidate.tokens, ratio: calibrationRatio)
            var linuxPath = ""

            switch part {
            case .toolResult(let id, let name, let content, let isError, let imgData, let imgMime, _, _, _):
                if content.count > 500 {
                    linuxPath = offloadContextContent(content, toolId: id, toolName: name)
                }
                if let imgData = imgData, imgData.count > 1024 {
                    let imgPath = offloadContextImage(imgData, toolId: id, mimeType: imgMime ?? "image/png")
                    if linuxPath.isEmpty { linuxPath = imgPath }
                }

                let stub = "\(Self.offloadedStubPrefix) Content (~\(candidateTokens) tokens, \(candidate.bytes) bytes) saved to: \(linuxPath)\nUse file_read tool to retrieve if needed."
                agentHistory[candidate.msgIdx].parts[candidate.partIdx] = .toolResult(
                    id: id, name: name, content: stub, isError: isError
                )

            case .toolUse(let id, let name, let input, _):
                if let content = input["content"] as? String {
                    linuxPath = offloadContextContent(content, toolId: id, toolName: name)
                }
                var newInput = input
                newInput["content"] = Self.offloadedStubNotice(
                    tokens: candidateTokens, bytes: candidate.bytes, linuxPath: linuxPath
                )
                agentHistory[candidate.msgIdx].parts[candidate.partIdx] = .toolUse(
                    id: id, name: name, input: newInput, isOffloadedArgument: true
                )

            case .imageData(let data, let mime, _):
                linuxPath = offloadContextImage(data, toolId: candidate.toolId, mimeType: mime)
                let stub = "\(Self.offloadedStubPrefix) Image (~\(candidateTokens) tokens, \(candidate.bytes) bytes) saved to: \(linuxPath)\nUse file_read tool to retrieve if needed."
                agentHistory[candidate.msgIdx].parts[candidate.partIdx] = .text(stub)

            case .text:
                continue
            }

            currentTokens -= candidateTokens
            freedTokens += candidateTokens
            offloadedCount += 1
            let afterPct = Int(Double(currentTokens) / Double(contextWindow) * 100)
            logger.info("  ✂ Offloaded #\(offloadedCount): [\(candidate.toolName)] id:\(candidate.toolId.prefix(8)) ~\(candidateTokens) tokens (\(candidate.bytes) bytes) → \(linuxPath) [now \(currentTokens) (\(afterPct)%)]")
        }

        if offloadedCount > 0 {
            let afterPct = Int(Double(currentTokens) / Double(contextWindow) * 100)
            logger.info("━━━ Context Offload Complete ━━━")
            logger.info("  Parts offloaded: \(offloadedCount)")
            logger.info("  Tokens freed: ~\(freedTokens)")
            logger.info("  Before: \(beforeTokens)/\(contextWindow) (\(pct)%)")
            logger.info("  After:  \(currentTokens)/\(contextWindow) (\(afterPct)%)")
            logger.info("  Delta:  -\(beforeTokens - currentTokens) tokens (-\(pct - afterPct)pp)")

            let sid = sessionId ?? "unknown"
            let toolsDir = Self.psycheOffloadsPersistentDir(for: sid)
                .appendingPathComponent("tools", isDirectory: true)
            let fileCount = (try? FileManager.default.contentsOfDirectory(atPath: toolsDir.path).count) ?? 0
            logger.info("  /var/psyche/offloads/tools/ — \(fileCount) files")
            logger.info("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
        }
        let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - offloadStart) * 1000)
        logger.info("[OffloadTiming] \(elapsedMs)ms scanned=\(candidateRange.count) candidates=\(candidates.count) offloaded=\(offloadedCount) budgetStop=\(stoppedByBudget) cacheHits=\(cache.hits) cacheMisses=\(cache.misses) force=\(force)")
    }

    /// Remove persistent psyche data for a given session.
    private func cleanupPsyche(for sid: String) {
        let fm = FileManager.default
        let persistDir = Self.psychePersistentBase.appendingPathComponent(sid, isDirectory: true)
        try? fm.removeItem(at: persistDir)
    }

    /// Sync a single psyche subdirectory bidirectionally between persistent storage and iSH-visible path.
    func migrateOffloadsIfNeeded(for sid: String) {
        let fm = FileManager.default
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let oldDir = lib.appendingPathComponent("PsycheChat/offloads/\(sid)", isDirectory: true)
        guard fm.fileExists(atPath: oldDir.path) else { return }

        let newDir = Self.psycheOffloadsPersistentDir(for: sid)
        try? fm.createDirectory(at: newDir, withIntermediateDirectories: true)

        if let files = try? fm.contentsOfDirectory(atPath: oldDir.path) {
            for file in files {
                let src = oldDir.appendingPathComponent(file)
                let dst = newDir.appendingPathComponent(file)
                try? fm.moveItem(at: src, to: dst)
            }
        }

        try? fm.removeItem(at: oldDir)
        logger.info("Migrated offloads for session \(sid) to new psyche path")
    }

    /// Bind-mount a session's psyche directories into iSH-visible /var/psyche/.
    func mountPsyche(for sid: String) {
        ensurePsycheSymlinks(for: sid)
        Task { await ISHExecutionCoordinator.shared.mountForSession(sid) }
    }

    /// data-container migration (the UUID rotates on every app update / reinstall; contents migrate).
    private static var containerMigrationChecked = false
    private static func noteContainerMigrationIfNeeded() {
        guard !containerMigrationChecked else { return }
        containerMigrationChecked = true
        let current = URL(fileURLWithPath: NSHomeDirectory()).lastPathComponent
        let key = "lastKnownDataContainerUUID"
        let previous = UserDefaults.standard.string(forKey: key)
        if let previous, previous != current {
            AppLogger(category: "PsycheSymlink").warning("[PsycheSymlink] Data container migrated \(previous.prefix(8))… → \(current.prefix(8))… (normal after an app update; contents were migrated by iOS). Session symlinks will be re-pointed as sessions mount.")
        }
        if previous != current {
            UserDefaults.standard.set(current, forKey: key)
        }
    }

    /// Create symlinks in the fakefs data/ directory so the file browser can access psyche directories
    /// without requiring the iSH kernel to be booted.
    nonisolated static func forceRemovePlaceholderDirectory(
        at path: URL, logger: AppLogger, label: String
    ) -> Bool {
        let fm = FileManager.default
        if (try? fm.removeItem(at: path)) != nil { return true }

        var failedChildren = 0
        if let contents = try? fm.contentsOfDirectory(at: path, includingPropertiesForKeys: nil) {
            for child in contents {
                do { try fm.removeItem(at: child) } catch {
                    failedChildren += 1
                    logger.error("[PsycheSymlink] \(label): cannot delete \(child.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }
        if rmdir(path.path) == 0 {
            logger.info("[PsycheSymlink] \(label): placeholder dir cleared via rmdir after emptying it")
            return true
        }

        var buf = stat()
        if lstat(path.path, &buf) != 0 { return true }
        logger.error("[PsycheSymlink] \(label): rmdir failed (errno=\(errno), undeletable children=\(failedChildren))")
        return false
    }

    private func ensurePsycheSymlinks(for sid: String) {
        let fm = FileManager.default
        let dataPath = RootfsManager.shared.dataPath
        Self.noteContainerMigrationIfNeeded()

        let psycheDataDir = dataPath.appendingPathComponent("var/psyche")
        try? fm.createDirectory(at: psycheDataDir, withIntermediateDirectories: true)

        let mappings: [(persistDir: URL, linuxDir: String)] = [
            (Self.psycheOffloadsPersistentDir(for: sid), Self.psycheOffloadsLinuxDir),
            (Self.psycheAttachmentsPersistentDir(for: sid), Self.psycheAttachmentsLinuxDir),
            (Self.psycheWorkspacePersistentDir(for: sid), Self.psycheWorkspaceLinuxDir),
            (Self.psycheBrowserPersistentDir(for: sid), Self.psycheBrowserLinuxDir),
            (Self.psycheMemoryPersistentDir, Self.psycheMemoryLinuxDir),
            (Self.psycheSkillsPersistentDir, Self.psycheSkillsLinuxDir),
            (Self.psycheSharedPersistentDir, Self.psycheSharedLinuxDir),
            (Self.psycheMcpServersPersistentDir, Self.psycheMcpServersLinuxDir),
        ]

        for (persistDir, linuxDir) in mappings {
            try? fm.createDirectory(at: persistDir, withIntermediateDirectories: true)
            let hostPath = dataPath.appendingPathComponent(String(linuxDir.dropFirst()))

            var lstatBuf = stat()
            let exists = lstat(hostPath.path, &lstatBuf) == 0

            if exists && (lstatBuf.st_mode & S_IFMT) == S_IFLNK {
                let resolved = hostPath.resolvingSymlinksInPath().standardized.path
                let expected = persistDir.resolvingSymlinksInPath().standardized.path
                if resolved == expected { continue }
                logger.info("[PsycheSymlink] \(linuxDir): stale symlink (-> \(resolved), want \(expected)), replacing")
                unlink(hostPath.path)
            } else if exists && (lstatBuf.st_mode & S_IFMT) == S_IFDIR {
                var moved = 0, skipped = 0
                if let contents = try? fm.contentsOfDirectory(at: hostPath, includingPropertiesForKeys: nil) {
                    for item in contents {
                        let dest = persistDir.appendingPathComponent(item.lastPathComponent)
                        if !fm.fileExists(atPath: dest.path) {
                            do {
                                try fm.moveItem(at: item, to: dest)
                                moved += 1
                            } catch {
                                logger.error("[PsycheSymlink] \(linuxDir): migrate FAILED for \(item.lastPathComponent): \(error.localizedDescription)")
                            }
                        } else {
                            skipped += 1
                        }
                    }
                }
                logger.info("[PsycheSymlink] \(linuxDir): real dir -> persistDir migration, moved=\(moved) skipped(existing)=\(skipped)")

                if !Self.forceRemovePlaceholderDirectory(at: hostPath, logger: logger, label: linuxDir) {
                    logger.error("[PsycheSymlink] \(linuxDir): could not clear placeholder dir at \(hostPath.path) — guest will keep seeing a shadowed local dir")
                    continue
                }
            } else if exists {
                logger.info("[PsycheSymlink] \(linuxDir): unexpected regular file at \(hostPath.path), removing")
                unlink(hostPath.path)
            }

            do {
                try fm.createSymbolicLink(at: hostPath, withDestinationURL: persistDir)
                logger.info("[PsycheSymlink] \(linuxDir): symlink created -> \(persistDir.path)")
            } catch {
                var after = stat()
                let kind: String
                if lstat(hostPath.path, &after) != 0 {
                    kind = "nothing"
                } else {
                    switch after.st_mode & S_IFMT {
                    case S_IFDIR: kind = "a real directory (guest is shadowed)"
                    case S_IFLNK: kind = "a symlink"
                    default: kind = "a regular file"
                    }
                }
                logger.error("[PsycheSymlink] \(linuxDir): createSymbolicLink FAILED: \(error.localizedDescription) — path now holds \(kind)")
            }
        }

        Self.refreshMountedFolderSymlinks()
    }

    /// Create/refresh `/var/psyche/mounts/<name>` symlinks for every entry in `MountedFoldersManager`.
    nonisolated static func refreshMountedFolderSymlinks() {
        if Thread.isMainThread {
            let snapshot = MainActor.assumeIsolated { mountedFolderSymlinkSnapshot() }
            Task.detached(priority: .utility) {
                performMountedFolderSymlinkRefresh(snapshot: snapshot)
            }
        } else {
            Task.detached(priority: .utility) {
                let snapshot = await MainActor.run { mountedFolderSymlinkSnapshot() }
                performMountedFolderSymlinkRefresh(snapshot: snapshot)
            }
        }
    }

    /// One mount's desired symlink state, captured on the main actor.
    struct MountedFolderSymlinkSpec: Sendable {
        let name: String
        let targetPath: String?
    }

    /// Cheap main-actor snapshot: reads `entries` and the `activeURLs` dictionary.
    @MainActor
    private static func mountedFolderSymlinkSnapshot() -> [MountedFolderSymlinkSpec] {
        let manager = MountedFoldersManager.shared
        return manager.entries.map { entry in
            MountedFolderSymlinkSpec(
                name: entry.name,
                targetPath: manager.resolvedURL(for: entry.id)?.path
            )
        }
    }

    /// Reconcile `/var/psyche/mounts/<name>` against `snapshot`.
    nonisolated private static func performMountedFolderSymlinkRefresh(
        snapshot: [MountedFolderSymlinkSpec]
    ) {
        let fm = FileManager.default
        let dataPath = RootfsManager.shared.dataPath
        let mountsDir = dataPath.appendingPathComponent("var/psyche/mounts", isDirectory: true)
        try? fm.createDirectory(at: mountsDir, withIntermediateDirectories: true)

        let desiredNames = Set(snapshot.map(\.name))

        if let existing = try? fm.contentsOfDirectory(atPath: mountsDir.path) {
            for entry in existing where !desiredNames.contains(entry) {
                let stalePath = mountsDir.appendingPathComponent(entry)
                var buf = stat()
                if lstat(stalePath.path, &buf) == 0,
                   (buf.st_mode & S_IFMT) == S_IFLNK {
                    unlink(stalePath.path)
                }
            }
        }

        for spec in snapshot {
            let link = mountsDir.appendingPathComponent(spec.name)
            guard let targetPath = spec.targetPath else {
                var buf = stat()
                if lstat(link.path, &buf) == 0 { unlink(link.path) }
                continue
            }

            var buf = stat()
            let exists = lstat(link.path, &buf) == 0
            if exists && (buf.st_mode & S_IFMT) == S_IFLNK {
                let current = try? fm.destinationOfSymbolicLink(atPath: link.path)
                if current == targetPath { continue }
                unlink(link.path)
            } else if exists {
                unlink(link.path)
            }
            try? fm.createSymbolicLink(
                atPath: link.path,
                withDestinationPath: targetPath
            )
        }
    }

    /// Save an attachment (image, media) to the session's persistent attachments directory.
    func saveAttachment(_ data: Data, filename: String) -> String? {
        let fm = FileManager.default
        let sid = sessionId ?? "unknown"

        let persistDir = Self.psycheAttachmentsPersistentDir(for: sid)
        try? fm.createDirectory(at: persistDir, withIntermediateDirectories: true)

        let persistPath = persistDir.appendingPathComponent(filename)
        guard (try? data.write(to: persistPath)) != nil else { return nil }

        let encoded = filename.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? filename
        return "psyche://attachments/\(encoded)"
    }

}

// MARK: - [T-offload-scan-cache] Scan range + per-part verdict cache

extension AIChatViewModel {
    /// First raw `agentHistory` index the offload scanner needs to look at.
    func offloadScanStartIndex() -> Int {
        guard let marker = cachedLatestMarker, marker.version >= 2,
              let anchorId = marker.lastCompactedMessageId,
              let anchorIdx = agentHistory.lastIndex(where: { $0.dbMessageId == anchorId }) else { return 0 }
        return anchorIdx + 1
    }

    /// Raw `agentHistory` indices of the pre-anchor warm-up messages that `effectiveAgentHistory` actually
    /// sends, plus the tool ids whose parts it prunes there.
    func offloadWarmUpScanPlan() -> (indices: [Int], prunedToolIds: Set<String>) {
        guard let marker = cachedLatestMarker, marker.version >= 2,
              let anchorId = marker.lastCompactedMessageId,
              let anchorIdx = agentHistory.lastIndex(where: { $0.dbMessageId == anchorId }) else { return ([], []) }
        let walkBack = walkBackUserTurnsBounded(anchorIdx: anchorIdx,
                                                maxUserTextTurns: Self.compactKeepRecentUserTurns,
                                                maxMessages: 100)
        if walkBack.priorIdx == nil, walkBack.stopReason == "messageCapWouldExceed",
           let pinned = Self.lastRealUserTextIndex(in: agentHistory, upToIncluding: anchorIdx) {
            return ([pinned], [])
        }
        guard let priorIdx = walkBack.priorIdx, priorIdx <= anchorIdx else { return ([], []) }
        var pruned: Set<String> = []
        for i in priorIdx...anchorIdx {
            for part in agentHistory[i].parts {
                if case .toolResult(let id, _, let content, _, _, _, _, _, _) = part, content.count > 1000 {
                    pruned.insert(id)
                }
            }
        }
        var kept: [Int] = []
        for i in priorIdx...anchorIdx {
            let survives = agentHistory[i].parts.contains { part in
                switch part {
                case .toolUse(let id, _, _, _): return !pruned.contains(id)
                case .toolResult(let id, _, _, _, _, _, _, _, _): return !pruned.contains(id)
                default: return true
                }
            }
            if survives { kept.append(i) }
        }
        while let first = kept.first, agentHistory[first].role != .user { kept.removeFirst() }
        if let drop = warmUpDropByMarker[marker.id] {
            kept = Array(kept.dropFirst(min(drop, kept.count)))
        }
        return (kept, pruned)
    }
}

/// Per-part verdicts of the context-offload scanner, keyed by the part's own identity.
@MainActor
final class OffloadScanCache {
    enum Verdict: UInt8 { case readback, alreadyOffloaded, tooSmall, candidate }

    struct Entry {
        var fingerprint: Int
        var verdict: Verdict
        /// Candidates only (0 otherwise).
        var bytes: Int
        /// ContextSizeMeter estimate, uncalibrated.
        var tokens: Int
        /// Scan generation of the last use, for LRU eviction.
        var lastUsed: UInt32
    }

    static let capacity = 4096

    private var entries: [String: Entry] = [:]
    private var generation: UInt32 = 0
    private(set) var hits = 0
    private(set) var misses = 0

    var count: Int { entries.count }

    func beginScan() {
        generation &+= 1
        hits = 0
        misses = 0
    }

    func lookup(_ key: String, fingerprint: Int) -> Entry? {
        guard var entry = entries[key], entry.fingerprint == fingerprint else {
            misses += 1
            return nil
        }
        hits += 1
        entry.lastUsed = generation
        entries[key] = entry
        return entry
    }

    func store(_ key: String, fingerprint: Int, verdict: Verdict, bytes: Int = 0, tokens: Int = 0) {
        entries[key] = Entry(fingerprint: fingerprint, verdict: verdict, bytes: bytes,
                             tokens: tokens, lastUsed: generation)
    }

    /// Evicts least-recently-used entries once over capacity.
    func endScan() {
        guard entries.count > Self.capacity else { return }
        let keep = Self.capacity * 3 / 4
        let victims = entries.sorted { $0.value.lastUsed < $1.value.lastUsed }
            .prefix(entries.count - keep)
        for (key, _) in victims { entries.removeValue(forKey: key) }
    }

    func removeAll() { entries.removeAll() }

    /// Cheap: UTF-8 length (O(1) for native strings) plus the first and last 32 bytes - an offload rewrite
    /// changes all of them.
    nonisolated static func fingerprint(content: String, extraBytes: Int, flag: Bool) -> Int {
        var h = Hasher()
        let utf8 = content.utf8
        h.combine(utf8.count)
        h.combine(extraBytes)
        h.combine(flag)
        h.combine(utf8.prefix(32).reduce(0) { $0 &* 31 &+ Int($1) })
        h.combine(utf8.suffix(32).reduce(0) { $0 &* 31 &+ Int($1) })
        return h.finalize()
    }

    /// Size plus both ends: image headers.
    nonisolated static func fingerprint(data: Data) -> Int {
        var h = Hasher()
        h.combine(data.count)
        h.combine(data.prefix(32))
        h.combine(data.suffix(32))
        return h.finalize()
    }
}
