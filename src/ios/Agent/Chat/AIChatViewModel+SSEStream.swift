import Foundation
import UIKit

private let logger = AppLogger(category: "AIChatVM")

// MARK: - Stream Stall Timeout

private final class StreamIteratorBox<T: Sendable>: @unchecked Sendable {
    private var iterator: AsyncThrowingStream<T, Error>.AsyncIterator
    init(_ stream: AsyncThrowingStream<T, Error>) {
        self.iterator = stream.makeAsyncIterator()
    }
    func next() async throws -> T? {
        try await iterator.next()
    }
}

/// The stream's stall watchdog: ONE ticking task per stream instead of a fresh 120s `Task.sleep` raced
/// against every event.
private final class StreamStallWatchdog: @unchecked Sendable {
    /// One `wait()` call.
    private final class Waiter {
        var continuation: CheckedContinuation<Void, Error>?
        var cancelled = false
    }

    private let lock = NSLock()
    private var waitingSince: Date?
    private var current: Waiter?
    private var firedError: Error?

    /// The loop started awaiting the next event.
    func beginWait(at date: Date) { lock.withLock { waitingSince = date } }
    /// An event arrived; processing it is not stall time.
    func endWait() { lock.withLock { waitingSince = nil } }
    /// When the current wait started, or nil while an event is being processed.
    var waitStart: Date? { lock.withLock { waitingSince } }

    /// Suspends until the watchdog fires (throws its error) or the calling task is cancelled (returns
    /// normally - the racing event already won).
    func wait() async throws {
        let waiter = Waiter()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                lock.lock()
                if let error = firedError {
                    lock.unlock()
                    c.resume(throwing: error)
                } else if waiter.cancelled {
                    lock.unlock()
                    c.resume()
                } else {
                    waiter.continuation = c
                    current = waiter
                    lock.unlock()
                }
            }
        } onCancel: {
            lock.lock()
            waiter.cancelled = true
            let c = waiter.continuation
            waiter.continuation = nil
            if current === waiter { current = nil }
            lock.unlock()
            c?.resume()
        }
    }

    /// Stall: resume the waiting side with `error`; any later wait throws it too.
    func fire(_ error: Error) {
        lock.lock()
        firedError = error
        let c = current?.continuation
        current?.continuation = nil
        current = nil
        lock.unlock()
        c?.resume(throwing: error)
    }
}

// MARK: - Background SSE Stream Processing

extension AIChatViewModel {

    // MARK: - Stall diagnostics helpers (#181)

    /// Millisecond-precision wall-clock stamp for stall diagnosis.
    nonisolated static func diagTimestamp(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss.SSS"
        return fmt.string(from: date)
    }

    /// Foreground/background at the instant the watchdog fired.
    @MainActor
    static func diagAppStateName() -> String {
        switch UIApplication.shared.applicationState {
        case .active: return "active"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
    }

    /// Short event-kind label for the arrival timeline.
    nonisolated static func diagEventName(_ event: AgentStreamEvent) -> String {
        switch event {
        case .contentBlockStart(let s):
            switch s {
            case .text: return "contentBlockStart(text)"
            case .toolUse(_, let name): return "contentBlockStart(tool:\(name))"
            }
        case .textDelta: return "textDelta"
        case .toolInputDelta(let name, _): return "toolInputDelta(\(name))"
        case .toolCallComplete(_, let name, _, _): return "toolCallComplete(\(name))"
        case .usage: return "usage"
        case .responseModel: return "responseModel"
        case .thinkingDelta: return "thinkingDelta"
        case .reasoningContent: return "reasoningContent"
        case .reasoningEcho: return "reasoningEcho"
        case .streamActivity: return "streamActivity"
        case .done(let stop): return "done(\(stop))"
        }
    }

    // MARK: - Background SSE Stream Processing

    /// Result of processing an SSE stream on a background thread.
    struct StreamResult {
        struct ToolEntry {
            let id: String
            let name: String
            let args: [String: Any]
            let blockIdx: Int
            let metadata: ToolCallMetadata?
            /// Last N `accumulated` JSON snapshots seen during streaming of this tool's input.
            let inputChunkRing: [String]
        }
        var assistantText: String = ""
        var spokenTextOffset: Int = 0
        /// Set true after the first textDelta stops the previous reply's TTS.
        var hasStoppedPreviousTTS = false
        /// Completed sentences extracted but not yet flushed to TTS - accumulated to the dynamic-window size
        /// before being sent as one coherent batch.
        var pendingSpeakBuffer: String = ""
        var toolEntries: [ToolEntry] = []
        var stopReason: AgentStopReason? = nil
        var turnUsage: TokenUsage = TokenUsage()
        /// Reasoning content from thinking models - must be stored and echoed back.
        var reasoningContent: String? = nil
        /// Native reasoning payload.
        var reasoningEcho: ReasoningEcho? = nil
        /// Accumulated thinking text for UI display.
        var thinkingText: String = ""
        /// True when the stream was cut short by an error (network drop, timeout, etc.). tool_use entries
        /// collected so far may have incomplete inputs (partialJson truncated).
        var isStreamInterrupted: Bool = false
        #if DEBUG
        var iterationUsage: TokenUsage = TokenUsage()
        #endif
    }

    /// Extract complete sentences from text starting at a character offset.
    // MARK: - Speech segmentation tuning (constants — adjust from logs)
    /// Tier-1 boundaries (highest priority): full-sentence terminators + newline.
    nonisolated static let speechEnders: Set<Character> = ["。", "！", "？", ".", "!", "?", "\n", "；", ";"]
    /// Tier-2 boundaries: weaker pause marks used only when a run grows too long without a tier-1 ender (so
    /// the implementation do not read an over-long unbroken clause).
    nonisolated static let speechPauses: Set<Character> = ["，", ",", "、", "：", ":"]
    /// Soft length (chars) past which a run is force-cut at the last pause mark.
    nonisolated static let speechSoftLimit = 60

    /// Static entry point so callers without a vm reference (long-press TTS, markdown preview read-aloud)
    /// can split text with the same segmenter.
    nonisolated static func splitIntoSpeechSegments(_ text: String) -> [String] {
        let (segments, _) = extractSentencesStatic(from: text, spokenOffset: 0)
        return segments.isEmpty ? [text] : segments
    }

    nonisolated func extractNewSentences(from text: String, spokenOffset: Int) -> (sentences: [String], newOffset: Int) {
        Self.extractSentencesStatic(from: text, spokenOffset: spokenOffset)
    }

    nonisolated private static func extractSentencesStatic(from text: String, spokenOffset: Int) -> (sentences: [String], newOffset: Int) {
        guard spokenOffset < text.count else { return ([], spokenOffset) }
        let startIndex = text.index(text.startIndex, offsetBy: spokenOffset)
        let remaining = Array(text[startIndex...])
        let enders = Self.speechEnders
        let pauses = Self.speechPauses
        let softLimit = Self.speechSoftLimit

        var units: [String] = []
        var consumed = 0
        var unitStart = 0
        var lastPause = -1

        func isFence(at idx: Int) -> Bool {
            idx + 2 < remaining.count && remaining[idx] == "`"
                && remaining[idx+1] == "`" && remaining[idx+2] == "`"
        }

        func isIntraNumberSeparator(at idx: Int) -> Bool {
            let ch = remaining[idx]
            guard ch == "." || ch == "," else { return false }
            guard idx > 0, idx + 1 < remaining.count else { return false }
            return remaining[idx - 1].isNumber && remaining[idx + 1].isNumber
        }

        var i = 0
        while i < remaining.count {
            if isFence(at: i) {
                var j = i + 3
                var foundClose = false
                while j < remaining.count {
                    if isFence(at: j) { foundClose = true; break }
                    j += 1
                }
                guard foundClose else { break }
                if i > unitStart { appendUnit(remaining[unitStart..<i], into: &units) }
                let afterClose = j + 3
                unitStart = afterClose; consumed = afterClose; i = afterClose; lastPause = -1
                continue
            }

            let ch = remaining[i]
            if isIntraNumberSeparator(at: i) {
                i += 1
                continue
            }
            if i == remaining.count - 1, (ch == "." || ch == ","), i > 0, remaining[i - 1].isNumber {
                break
            }
            if pauses.contains(ch) { lastPause = i }

            let runLen = i - unitStart + 1
            let isEnder = enders.contains(ch)
            let forceCut = !isEnder && runLen >= softLimit && lastPause >= unitStart

            if isEnder {
                appendUnit(remaining[unitStart...i], into: &units)
                i += 1; unitStart = i; consumed = i; lastPause = -1
            } else if forceCut {
                appendUnit(remaining[unitStart...lastPause], into: &units)
                unitStart = lastPause + 1; consumed = unitStart; i += 1; lastPause = -1
            } else {
                i += 1
            }
        }
        return (units, spokenOffset + consumed)
    }

    /// Trim, strip Markdown lead-in markers, and append if non-empty/speakable.
    nonisolated private static func appendUnit(_ slice: ArraySlice<Character>, into units: inout [String]) {
        var s = String(slice).trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = s.first, "#>-*".contains(first) {
            s.removeFirst()
            s = s.trimmingCharacters(in: .whitespaces)
        }
        if let r = s.range(of: "^\\d+[.)]\\s+", options: .regularExpression) {
            s.removeSubrange(r)
        }
        guard !s.isEmpty else { return }
        if s.range(of: "[\\p{L}\\p{N}]", options: .regularExpression) == nil { return }
        if s.range(of: "^https?://\\S+$", options: .regularExpression) != nil { return }
        units.append(s)
    }

    /// Process SSE stream events on a background thread, dispatching batched UI updates to MainActor.
    nonisolated func processStreamEvents(
        stream: AsyncThrowingStream<AgentStreamEvent, Error>,
        msgIdx: Int,
        provider: any AgentProvider
    ) async throws -> StreamResult {
        var result = StreamResult()
        var currentTextBlockIdx: Int? = nil
        var currentThinkingBlockIdx: Int? = nil
        let speakEnabled = await MainActor.run { self.speakEnabled }
        await MainActor.run { VoiceLog.log("stream start: speakEnabled snapshot=\(self.speakEnabled)") }

        var lastTextDeltaFlush: Date = .distantPast
        var lastTextDeltaFlushedLength: Int = 0
        var lastThinkingDeltaFlush: Date = .distantPast
        var lastFileWriteStreamUpdate: Date = .distantPast
        var lastToolInputStreamUpdate: Date = .distantPast
        var lastToolInputScroll: Date = .distantPast
        var currentStreamingToolId: String? = nil
        /// Per-tool-id ring of the most recent `accumulated` snapshots seen in `.toolInputDelta`.
        var toolInputChunkRings: [String: [String]] = [:]
        let toolInputChunkRingMax = 10

        var dedupeStartCounts: [String: Int] = [:]
        var dedupeCompleteCounts: [String: Int] = [:]
        func dedupeToolStartId(_ raw: String) -> String {
            let n = (dedupeStartCounts[raw] ?? 0) + 1
            dedupeStartCounts[raw] = n
            if n == 1 { return raw }
            let renamed = "\(raw)-\(n)"
            logger.warning("[ToolDedupe] duplicate tool_call id on stream start: '\(raw)' #\(n) → renamed '\(renamed)'")
            return renamed
        }
        func dedupeToolCompleteId(_ raw: String) -> String {
            let n = (dedupeCompleteCounts[raw] ?? 0) + 1
            dedupeCompleteCounts[raw] = n
            if n == 1 { return raw }
            return "\(raw)-\(n)"
        }

        let stallTimeoutSeconds: TimeInterval = provider.responseIdleTimeout
        var _streamError: Error? = nil
        let iterBox = StreamIteratorBox(stream)
        let streamDiagSession = await MainActor.run { self.sessionId ?? "nil" }
        let streamDiagModel = provider.model.id
        var lastEventAt = Date()
        var eventSeq = 0
        logger.info("[StreamDiag] stream open session=\(streamDiagSession) provider=\(provider.name) model=\(streamDiagModel) at=\(Self.diagTimestamp(Date()))")
        CrashBreadcrumbs.record("req.start", detail: streamDiagModel)
        defer { CrashBreadcrumbs.record("req.end", detail: streamDiagModel) }
        let stallWatchdog = StreamStallWatchdog()
        let stallTick = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let waitStart = stallWatchdog.waitStart else { continue }
                let firedAt = Date()
                let measured = firedAt.timeIntervalSince(waitStart)
                guard measured >= stallTimeoutSeconds else { continue }
                let appState = await MainActor.run { Self.diagAppStateName() }
                logger.error(
                    "[StreamDiag][STALL] watchdog fired session=\(streamDiagSession) provider=\(provider.name) model=\(streamDiagModel) "
                    + "nominal=\(Int(stallTimeoutSeconds))s measured=\(String(format: "%.1f", measured))s "
                    + "appState=\(appState) iterStart=\(Self.diagTimestamp(waitStart)) firedAt=\(Self.diagTimestamp(firedAt))"
                )
                stallWatchdog.fire(LLMError.transientError(message: "No response from the server for \(Int(stallTimeoutSeconds)) seconds — the stream stalled mid-generation"))
                return
            }
        }
        defer { stallTick.cancel() }
        do {
        while true {
            stallWatchdog.beginWait(at: Date())
            let maybeEvent: AgentStreamEvent? = try await withThrowingTaskGroup(of: AgentStreamEvent?.self) { group in
                group.addTask { try await iterBox.next() }
                group.addTask {
                    try await stallWatchdog.wait()
                    return nil
                }
                let result = try await group.next()!
                group.cancelAll()
                return result
            }
            stallWatchdog.endWait()
            guard let event = maybeEvent else { break }
            try Task.checkCancellation()
            do {
                let now = Date()
                let gap = now.timeIntervalSince(lastEventAt)
                eventSeq += 1
                if eventSeq <= 5 || gap >= 5 {
                    logger.info("[StreamDiag] event #\(eventSeq) \(Self.diagEventName(event)) gap=\(String(format: "%.2f", gap))s at=\(Self.diagTimestamp(now)) session=\(streamDiagSession)")
                }
                lastEventAt = now
            }

            switch event {
            case .contentBlockStart(let start):
                await MainActor.run {
                    guard msgIdx < messages.count else { return }
                    if messages[msgIdx].isAwaitingModelResponse {
                        messages[msgIdx].isAwaitingModelResponse = false
                    }
                }
                switch start {
                case .text:
                    if let thinkIdx = currentThinkingBlockIdx, !result.thinkingText.isEmpty {
                        await MainActor.run {
                            guard msgIdx < messages.count,
                                  thinkIdx < messages[msgIdx].blocks.count else { return }
                            messages[msgIdx].blocks[thinkIdx].flushThinkingBuffer()
                        }
                        currentThinkingBlockIdx = nil
                        result.thinkingText = ""
                    }
                    if currentTextBlockIdx == nil {
                        let idx = await MainActor.run {
                            guard msgIdx < messages.count else { return -1 }
                            let blockCount = messages[msgIdx].blocks.count
                            let prevBlockKind: String = blockCount > 0 ? "\(messages[msgIdx].blocks[blockCount - 1].kind)" : "none"
                            messages[msgIdx].blocks.append(
                                AssistantBlock(kind: .text, content: "")
                            )
                            logger.info("[TextDrift] New empty text block appended at idx=\(blockCount) prevBlockKind=\(prevBlockKind) totalBlocks=\(blockCount + 1)")
                            if let sid = self.sessionId {
                                SessionActivityTracker.shared.updateToolInfo(sessionId: sid, toolName: "text", toolStatus: "streaming")
                            }
                            return messages[msgIdx].blocks.count - 1
                        }
                        guard idx >= 0 else { continue }
                        currentTextBlockIdx = idx
                    }
                case .toolUse(let rawTuId, let name):
                    let tuId = dedupeToolStartId(rawTuId)
                    if let thinkIdx = currentThinkingBlockIdx, !result.thinkingText.isEmpty {
                        await MainActor.run {
                            guard msgIdx < messages.count,
                                  thinkIdx < messages[msgIdx].blocks.count else { return }
                            messages[msgIdx].blocks[thinkIdx].flushThinkingBuffer()
                        }
                        currentThinkingBlockIdx = nil
                        result.thinkingText = ""
                    }
                    let assistantText = result.assistantText
                    let textIdx = currentTextBlockIdx
                    let blockKind: AssistantBlockKind = switch name {
                    case "shell_execute": .shellTool(command: "")
                    case "file_read": .fileReadTool(path: "")
                    case "file_write": .fileWriteTool(path: "")
                    case "file_edit": .fileEditTool(path: "")
                    case "browser_use": .browserTool(action: "")
                    case "read_image": .readImageTool(path: "")
                    case "memory_write", "memory_get",
                         AIChatViewModel.readOwnChatToolName,
                         AIChatViewModel.listBotsToolName,
                         AIChatViewModel.createBotToolName,
                         AIChatViewModel.updateBotProfileToolName,
                         AIChatViewModel.coordinateBotsToolName,
                         AIChatViewModel.handoffStatusToolName,
                         AIChatViewModel.listRoomsToolName,
                         AIChatViewModel.postToRoomToolName,
                         AIChatViewModel.createRoomToolName,
                         BotGuides.toolName:
                        .memoryTool(action: name)
                    case SubAgentDefinition.toolName: .delegateTool(title: "")
                    case UserAskTool.name: .userAskTool  // [T-user-ask]
                    default: .shellTool(command: name)
                    }
                    if name == "file_write" || name == "file_edit" {
                        lastFileWriteStreamUpdate = .distantPast
                    }
                    lastToolInputStreamUpdate = .distantPast
                    if let textIdx, !assistantText.isEmpty {
                        lastTextDeltaFlushedLength = assistantText.count
                        let prepared = prepareMarkdownForRender(assistantText)
                        let parsed = MarkdownContent(prepared)
                        await MainActor.run {
                            guard msgIdx < messages.count, textIdx < messages[msgIdx].blocks.count else { return }
                            let block = messages[msgIdx].blocks[textIdx]
                            let wasEmpty = block.content.isEmpty
                            block.content = assistantText
                            block.cachedMarkdown = parsed
                            cacheAttributedString(for: block)
                            publishUnlessTransitioning()
                            if wasEmpty {
                                blockContentFilledSignal.send((
                                    messageId: messages[msgIdx].id,
                                    blockId: block.id
                                ))
                            }
                        }
                        await Task.yield()
                    }
                    await MainActor.run {
                        guard msgIdx < messages.count else { return }
                        #if DEBUG
                        let priorMatches = messages[msgIdx].blocks.filter { $0.toolUseId == tuId }.count
                        if priorMatches > 0 {
                            logger.error("[ToolUseId] COLLISION on append! tuId=\(tuId) name=\(name) — \(priorMatches) existing block(s) already carry this id (dedupe broken or stream re-emitted same start)")
                        }
                        logger.info("[ToolUseId] APPEND tuId=\(tuId) name=\(name) rawIdWasDedupedFrom=\(rawTuId == tuId ? "n/a" : rawTuId) totalBlocksAfter=\(messages[msgIdx].blocks.count + 1)")
                        #endif
                        let toolBlock = AssistantBlock(kind: blockKind, content: "", toolStatus: .streaming(bytes: 0), toolUseId: tuId)
                        toolBlock.toolStartTime = Date()
                        messages[msgIdx].blocks.append(toolBlock)
                        #if DEBUG
                        logger.debug("[TOOL:CREATED] \(name) id:\(tuId.prefix(20)) displayText=\"\(toolBlock.toolSummary ?? toolBlock.toolDescription)\" content=\"\"")
                        #endif
                        logger.info("[ToolLifecycle] RECEIVED toolId=\(tuId.prefix(20)) tool=\(name) sid=\(self.sessionId?.prefix(8) ?? "nil") appState=\(UIApplication.shared.applicationState == .active ? "fg" : "bg") suspended=\(self.streamingUIUpdatesSuspended) isProcessing=\(self.isProcessing)")
                        publishUnlessTransitioning()
                        scrollToBottomSignal.send()
                    }
                    currentStreamingToolId = tuId
                }

            case .textDelta(let text):
                if let blockIdx = currentTextBlockIdx {
                    result.assistantText += text

                    let liveSpeak = await MainActor.run { self.speakEnabled }
                    if liveSpeak {
                        if !result.hasStoppedPreviousTTS {
                            result.hasStoppedPreviousTTS = true
                            await MainActor.run {
                                guard !self.hasClearedTTSForCurrentTurn else { return }
                                self.hasClearedTTSForCurrentTurn = true
                                self.stopSpeechForThisSession()
                            }
                        }
                        let (sentences, newOffset) = extractNewSentences(from: result.assistantText, spokenOffset: result.spokenTextOffset)
                        if !sentences.isEmpty {
                            result.spokenTextOffset = newOffset
                            if !result.pendingSpeakBuffer.isEmpty { result.pendingSpeakBuffer += "\n" }
                            result.pendingSpeakBuffer += sentences.joined(separator: "\n")
                            let buffered = result.pendingSpeakBuffer
                            result.pendingSpeakBuffer = await MainActor.run { self.feedDynamicTTS(buffered, force: false) }
                        }
                    }

                    let now = Date()
                    let elapsed = now.timeIntervalSince(lastTextDeltaFlush)
                    let len = result.assistantText.count
                    let unflushed = len - lastTextDeltaFlushedLength
                    let throttle: TimeInterval = len < 500 ? 0.20
                                                : len < 2000 ? 0.30
                                                : len < 32_000 ? 0.50
                                                : len < 64_000 ? 1.00
                                                : len < 128_000 ? 1.50
                                                : 2.00

                    let newlineFlush = len < 5000 && text.contains("\n") && unflushed >= 50

                    if elapsed >= throttle || newlineFlush {
                        lastTextDeltaFlush = now
                        lastTextDeltaFlushedLength = len
                        let snapshot = result.assistantText
                        let prepared = prepareMarkdownForRender(snapshot)
                        let parsed = MarkdownContent(prepared)
                        await MainActor.run {
                            guard msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count else { return }
                            self.setStreamingTextBlockContent(
                                msgIdx: msgIdx,
                                blockIdx: blockIdx,
                                text: snapshot,
                                parsedMarkdown: parsed,
                                cacheAttributedString: false,
                                requestScroll: true
                            )
                        }
                    }
                }

            case .toolInputDelta(let name, let accumulated):
                if let toolId = currentStreamingToolId {
                    var ring = toolInputChunkRings[toolId] ?? []
                    ring.append(accumulated)
                    if ring.count > toolInputChunkRingMax {
                        ring.removeFirst(ring.count - toolInputChunkRingMax)
                    }
                    toolInputChunkRings[toolId] = ring
                }
                let now = Date()
                let throttleInterval: TimeInterval = (name == "file_write" || name == "file_edit") ? 1.0 : 0.20
                let lastUpdate = (name == "file_write" || name == "file_edit") ? lastFileWriteStreamUpdate : lastToolInputStreamUpdate
                if now.timeIntervalSince(lastUpdate) < throttleInterval {
                    continue
                }
                if name == "file_write" || name == "file_edit" {
                    lastFileWriteStreamUpdate = now
                } else {
                    lastToolInputStreamUpdate = now
                }

                let streamingToolIdSnapshot = currentStreamingToolId
                let updateInfo: (blockIdx: Int, blk: AssistantBlock)? = await MainActor.run {
                    guard msgIdx < messages.count else { return nil }
                    if let toolId = streamingToolIdSnapshot,
                       let blockIdx = messages[msgIdx].blocks.indices.last(where: {
                           messages[msgIdx].blocks[$0].toolUseId == toolId
                       }) {
                        return (blockIdx, messages[msgIdx].blocks[blockIdx])
                    }
                    guard let blockIdx = messages[msgIdx].blocks.indices.last(where: {
                        messages[msgIdx].blocks[$0].toolStatus != nil
                    }) else { return nil }
                    return (blockIdx, messages[msgIdx].blocks[blockIdx])
                }
                guard let (_, blk) = updateInfo else { continue }

                let kindUpdate: AssistantBlockKind? = {
                    switch name {
                    case "file_write":
                        if let path = extractPartialStringValue("path", from: accumulated) {
                            return .fileWriteTool(path: path)
                        }
                    case "file_edit":
                        if let path = extractPartialStringValue("path", from: accumulated) {
                            return .fileEditTool(path: path)
                        }
                    case "file_read":
                        if let path = extractPartialStringValue("path", from: accumulated) {
                            return .fileReadTool(path: path)
                        }
                    case "shell_execute":
                        if let cmd = extractPartialStringValue("command", from: accumulated) {
                            return .shellTool(command: cmd)
                        }
                    case "browser_use":
                        if let action = extractPartialStringValue("action", from: accumulated) {
                            return .browserTool(action: action)
                        }
                    case "read_image":
                        if let path = extractPartialStringValue("path", from: accumulated) {
                            return .readImageTool(path: path)
                        }
                    default: break
                    }
                    return nil
                }()

                let (preview, desc) = toolInputPreview(name: name, json: accumulated)
                let byteCount = accumulated.utf8.count
                let partialURL: String? = (name == "browser_use")
                    ? extractPartialStringValue("url", from: accumulated)
                    : nil
                let streamingContent: String? = (name == "file_write" || name == "file_edit") ? extractPartialStringValue("old_string", from: accumulated) ?? extractPartialStringValue("content", from: accumulated) : nil
                let shouldScroll = now.timeIntervalSince(lastToolInputScroll) >= 0.10
                if shouldScroll { lastToolInputScroll = now }
                await MainActor.run {
                    if let kindUpdate { blk.kind = kindUpdate }
                    let hadSummary = blk.toolSummary != nil
                    if let preview { blk.content = preview }
                    if let desc { blk.toolSummary = desc }
                    if let streamingContent { blk.streamingFileContent = streamingContent }
                    let streamingBrowserURL = partialURL ?? ((name == "browser_use") ? browserTabPool.activeManager?.currentURL : nil)
                    if let streamingBrowserURL, !streamingBrowserURL.isEmpty { blk.browserURL = streamingBrowserURL }
                    blk.toolStatus = .streaming(bytes: byteCount)
                    #if DEBUG
                    let displayContent = preview ?? blk.content
                    logger.debug("[TOOL:STREAMING] \(name) displayText=\"\(blk.toolSummary ?? blk.toolDescription)\" content=\"\(displayContent.prefix(120))\" bytes:\(byteCount)")
                    #endif
                    if !hadSummary && blk.toolSummary != nil {
                        publishUnlessTransitioning()
                    }
                    if shouldScroll { scrollToBottomSignal.send() }
                }

            case .toolCallComplete(let rawId, let name, let args, let metadata):
                let id = dedupeToolCompleteId(rawId)
                let content = makeToolPreview(name: name, args: args)
                let assistantText = result.assistantText
                let textIdx = currentTextBlockIdx

                if !result.pendingSpeakBuffer.isEmpty {
                    let buf = result.pendingSpeakBuffer
                    result.pendingSpeakBuffer = ""
                    _ = await MainActor.run { self.feedDynamicTTS(buf, force: true) }
                }

                let remainingTextForTool: String
                if result.spokenTextOffset < result.assistantText.count {
                    let startIdx = result.assistantText.index(result.assistantText.startIndex, offsetBy: result.spokenTextOffset)
                    remainingTextForTool = String(result.assistantText[startIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    result.spokenTextOffset = result.assistantText.count
                } else {
                    remainingTextForTool = ""
                }

                let freshParsedMarkdown: MarkdownContent? = (textIdx != nil && !assistantText.isEmpty)
                    ? MarkdownContent(prepareMarkdownForRender(assistantText))
                    : nil

                let blockIdx: Int = await MainActor.run {
                    guard msgIdx < messages.count, !messages[msgIdx].blocks.isEmpty else { return -1 }
                    let blockIdx = messages[msgIdx].blocks.indices.last(where: {
                        messages[msgIdx].blocks[$0].toolUseId == id
                    }) ?? messages[msgIdx].blocks.indices.last(where: {
                        messages[msgIdx].blocks[$0].toolStatus != nil
                    }) ?? (messages[msgIdx].blocks.count - 1)
                    guard blockIdx >= 0, blockIdx < messages[msgIdx].blocks.count else { return -1 }

                    messages[msgIdx].blocks[blockIdx].content = content
                    messages[msgIdx].blocks[blockIdx].toolStatus = .running
                    messages[msgIdx].blocks[blockIdx].streamingFileContent = nil
                    switch name {
                    case "file_write":
                        if let path = args["path"] as? String {
                            messages[msgIdx].blocks[blockIdx].kind = .fileWriteTool(path: path)
                        }
                    case "file_edit":
                        if let path = args["path"] as? String {
                            messages[msgIdx].blocks[blockIdx].kind = .fileEditTool(path: path)
                        }
                    case "file_read":
                        if let path = args["path"] as? String {
                            messages[msgIdx].blocks[blockIdx].kind = .fileReadTool(path: path)
                        }
                    case "shell_execute":
                        if let cmd = args["command"] as? String {
                            messages[msgIdx].blocks[blockIdx].kind = .shellTool(command: cmd)
                        }
                    case "browser_use":
                        if let action = args["action"] as? String {
                            messages[msgIdx].blocks[blockIdx].kind = .browserTool(action: action)
                        }
                        if let url = args["url"] as? String {
                            messages[msgIdx].blocks[blockIdx].browserURL = url
                        } else if let mgr = browserTabPool.activeManager {
                            let cur = mgr.currentURL
                            if !cur.isEmpty {
                                messages[msgIdx].blocks[blockIdx].browserURL = cur
                            }
                        }
                    case "read_image":
                        if let path = args["path"] as? String {
                            messages[msgIdx].blocks[blockIdx].kind = .readImageTool(path: path)
                        }
                    default: break
                    }
                    if let argsData = try? JSONSerialization.data(withJSONObject: args),
                       let argsStr = String(data: argsData, encoding: .utf8) {
                        messages[msgIdx].blocks[blockIdx].toolInputArgs = argsStr
                    }
                    if let desc = args["tool_title"] as? String {
                        messages[msgIdx].blocks[blockIdx].toolSummary = desc
                    }
                    if let sid = self.sessionId {
                        let blk = messages[msgIdx].blocks[blockIdx]
                        let snippet = blk.toolSummary ?? blk.toolDescription
                        SessionActivityTracker.shared.updateToolInfo(sessionId: sid, toolName: name, toolStatus: snippet)
                        logger.info("[ToolLifecycle] RENDERED_STATUSBAR toolId=\(id.prefix(20)) tool=\(name) sid=\(sid.prefix(8)) appState=\(UIApplication.shared.applicationState == .active ? "fg" : "bg") suspended=\(self.streamingUIUpdatesSuspended) isProcessing=\(self.isProcessing)")
                    }
                    let speakDesc: String
                    do {
                        let blk = messages[msgIdx].blocks[blockIdx]
                        speakDesc = blk.toolSummary ?? blk.toolDescription
                        #if DEBUG
                        logger.debug("[TOOL:RUNNING] \(name) id:\(id.prefix(8)) displayText=\"\(speakDesc)\" content=\"\(blk.content.prefix(120))\"")
                        #endif
                    }
                    if !remainingTextForTool.isEmpty { self.speakQueued(remainingTextForTool) }
                    self.speakQueued(Self.makeToolSpeech(name: name, args: args, title: messages[msgIdx].blocks[blockIdx].toolSummary))
                    scrollToBottomSignal.send()

                    if let textIdx, let freshParsedMarkdown, !assistantText.isEmpty,
                       textIdx < messages[msgIdx].blocks.count {
                        self.setStreamingTextBlockContent(
                            msgIdx: msgIdx,
                            blockIdx: textIdx,
                            text: assistantText,
                            parsedMarkdown: freshParsedMarkdown,
                            cacheAttributedString: true,
                            requestScroll: false
                        )
                    }
                    return blockIdx
                }
                currentStreamingToolId = nil
                guard blockIdx >= 0 else { continue }
                let harvestedRing = toolInputChunkRings.removeValue(forKey: id) ?? []
                result.toolEntries.append(StreamResult.ToolEntry(id: id, name: name, args: args, blockIdx: blockIdx, metadata: metadata, inputChunkRing: harvestedRing))

                if let geminiProvider = provider as? GeminiAgentProvider {
                    geminiProvider.recordToolCallMetadata(id: id, metadata: metadata)
                } else if let antigravityProvider = provider as? AntigravityAgentProvider {
                    antigravityProvider.recordToolCallMetadata(id: id, metadata: metadata)
                }

                currentTextBlockIdx = nil
                result.assistantText = ""
                result.spokenTextOffset = 0

            case .thinkingDelta(let text):
                if currentThinkingBlockIdx == nil {
                    let idx = await MainActor.run { () -> Int in
                        guard msgIdx < messages.count else { return -1 }
                        messages[msgIdx].blocks.append(
                            AssistantBlock(kind: .thinking, content: "")
                        )
                        if let sid = self.sessionId {
                            SessionActivityTracker.shared.updateToolInfo(sessionId: sid, toolName: "thinking", toolStatus: "")
                        }
                        return messages[msgIdx].blocks.count - 1
                    }
                    guard idx >= 0 else { continue }
                    currentThinkingBlockIdx = idx
                    result.thinkingText = ""
                }
                result.thinkingText += text
                let thinkingBlockIdxSnapshot = currentThinkingBlockIdx
                await MainActor.run {
                    guard msgIdx < self.messages.count,
                          let thinkIdx = thinkingBlockIdxSnapshot,
                          thinkIdx < self.messages[msgIdx].blocks.count else { return }
                    self.messages[msgIdx].blocks[thinkIdx].appendThinkingDelta(text)
                }
                let thinkNow = Date()
                let flushInterval = AssistantBlock.thinkingFlushInterval(forLength: result.thinkingText.count)
                if thinkNow.timeIntervalSince(lastThinkingDeltaFlush) >= flushInterval {
                    lastThinkingDeltaFlush = thinkNow
                    await MainActor.run {
                        guard msgIdx < self.messages.count,
                              let thinkIdx = thinkingBlockIdxSnapshot,
                              thinkIdx < self.messages[msgIdx].blocks.count else { return }
                        self.messages[msgIdx].blocks[thinkIdx].flushThinkingBuffer()
                        self.publishUnlessTransitioning()
                        if self.isNearBottom { self.scrollToBottomSignal.send() }
                    }
                }

            case .reasoningContent(let rc):
                result.reasoningContent = rc

            case .reasoningEcho(let echo):
                result.reasoningEcho = echo

            case .usage(let u):
                result.turnUsage.add(u)
                #if DEBUG
                result.iterationUsage.add(u)
                #endif

            case .streamActivity:
                break

            case .responseModel(let reported):
                await MainActor.run { self.noteResponseModel(reported) }

            case .done(let reason):
                if let thinkIdx = currentThinkingBlockIdx, !result.thinkingText.isEmpty {
                    let finalThinking = result.thinkingText
                    await MainActor.run {
                        guard msgIdx < messages.count,
                              thinkIdx < messages[msgIdx].blocks.count else { return }
                        messages[msgIdx].blocks[thinkIdx].content = finalThinking
                    }
                }
                if let prior = result.stopReason, prior != .endTurn, reason == .endTurn {
                    logger.info("[StopReason] keeping \(prior) over later .endTurn")
                } else {
                    result.stopReason = reason
                }
            }
        }
        try Task.checkCancellation()
        } catch is CancellationError {
            let cancelledText = result.assistantText
            if let blockIdx = currentTextBlockIdx, !cancelledText.isEmpty {
                await MainActor.run {
                    guard msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count else { return }
                    self.setStreamingTextBlockContent(
                        msgIdx: msgIdx,
                        blockIdx: blockIdx,
                        text: cancelledText,
                        parsedMarkdown: MarkdownContent(prepareMarkdownForRender(cancelledText)),
                        cacheAttributedString: true,
                        requestScroll: false
                    )
                }
            }
            throw CancellationError()
        } catch {
            result.isStreamInterrupted = true
            _streamError = error
        }
        if let err = _streamError { throw err }
        if result.spokenTextOffset < result.assistantText.count {
            let (tail, newOffset) = extractNewSentences(from: result.assistantText, spokenOffset: result.spokenTextOffset)
            result.spokenTextOffset = newOffset
            let leftover = tail.joined(separator: "\n")
            if !leftover.isEmpty {
                if !result.pendingSpeakBuffer.isEmpty { result.pendingSpeakBuffer += "\n" }
                result.pendingSpeakBuffer += leftover
            }
            if result.spokenTextOffset < result.assistantText.count {
                let startIdx = result.assistantText.index(result.assistantText.startIndex, offsetBy: result.spokenTextOffset)
                let rawTail = String(result.assistantText[startIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                result.spokenTextOffset = result.assistantText.count
                if !rawTail.isEmpty {
                    if !result.pendingSpeakBuffer.isEmpty { result.pendingSpeakBuffer += "\n" }
                    result.pendingSpeakBuffer += rawTail
                }
            }
        }
        if !result.pendingSpeakBuffer.isEmpty {
            let buf = result.pendingSpeakBuffer
            result.pendingSpeakBuffer = ""
            _ = await MainActor.run { self.feedDynamicTTS(buf, force: true) }
        }
        return result
    }

    /// Create initial display content from tool name and parsed arguments.
    nonisolated static func makeToolSpeech(name: String, args: [String: Any], title: String?) -> String {
        let zh = (title?.range(of: "\\p{Han}", options: .regularExpression) != nil)
        func fileName(_ p: String?) -> String {
            guard let p, !p.isEmpty else { return zh ? "文件" : "a file" }
            return (p as NSString).lastPathComponent
        }
        func clip(_ s: String?, _ n: Int) -> String? {
            guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
            return s.count > n ? String(s.prefix(n)) + "…" : s
        }
        let detail = clip(title, 40)

        switch name {
        case "shell_execute":
            let d = detail ?? clip(args["command"] as? String, 40) ?? ""
            return zh ? "正在执行脚本:\(d)" : "Executing script: \(d)"
        case "file_read":
            let d = detail ?? fileName(args["path"] as? String)
            return zh ? "正在读取文件:\(d)" : "Reading file: \(d)"
        case "file_write":
            let d = detail ?? fileName(args["path"] as? String)
            return zh ? "正在写入文件:\(d)" : "Writing file: \(d)"
        case "file_edit":
            let d = detail ?? fileName(args["path"] as? String)
            return zh ? "正在编辑文件:\(d)" : "Editing file: \(d)"
        case "browser_use":
            let d = detail ?? clip(args["action"] as? String, 40) ?? ""
            return zh ? "正在操作浏览器:\(d)" : "Using browser: \(d)"
        case "read_image":
            let d = detail ?? fileName(args["path"] as? String)
            return zh ? "正在读取图片:\(d)" : "Reading image: \(d)"
        default:
            let d = detail ?? name
            return zh ? "正在执行:\(d)" : "Running: \(d)"
        }
    }

    nonisolated private func makeToolPreview(name: String, args: [String: Any]) -> String {
        switch name {
        case "shell_execute":
            return "Executing..."
        case "file_read":
            return "Reading \((args["path"] as? String) ?? "?")..."
        case "file_write":
            return "Writing \((args["path"] as? String) ?? "?")..."
        case "file_edit":
            return "Editing \((args["path"] as? String) ?? "?")..."
        case "browser_use":
            return "Browser: \((args["action"] as? String) ?? "?")..."
        case "read_image":
            return "Reading image \((args["path"] as? String) ?? "?")..."
        default:
            return "Tool: \(name)"
        }
    }

    /// Extract a human-readable preview from streaming partial JSON for tool input.
    nonisolated private func toolInputPreview(name: String, json: String) -> (preview: String?, description: String?) {
        let desc = extractPartialStringValue("tool_title", from: json)

        switch name {
        case "shell_execute":
            if let val = extractPartialStringValue("command", from: json) {
                return ("\(val)", desc)
            }
        case "file_read":
            if let val = extractPartialStringValue("path", from: json) {
                return ("Reading \(val)...", desc)
            }
        case "file_write":
            let path = extractPartialStringValue("path", from: json)
            let content = extractPartialStringValue("content", from: json)
            if let path, let content {
                let bytes = content.utf8.count
                if bytes > 100 {
                    return ("Writing \(path)  (\(formatBytes(bytes)) received)", desc)
                } else {
                    return ("Writing \(path)...", desc)
                }
            } else if let path {
                return ("Writing \(path)...", desc)
            } else if let content {
                let bytes = content.utf8.count
                if bytes > 100 {
                    return ("Writing...  (\(formatBytes(bytes)) received)", desc)
                }
                return ("Writing...", desc)
            }
        case "file_edit":
            if let path = extractPartialStringValue("path", from: json) {
                return ("Editing \(path)...", desc)
            }
        case "browser_use":
            if let action = extractPartialStringValue("action", from: json) {
                let detail: String
                if let url = extractPartialStringValue("url", from: json) {
                    detail = " \(url)"
                } else if let sel = extractPartialStringValue("selector", from: json) {
                    detail = " \(sel)"
                } else {
                    detail = ""
                }
                return ("Browser: \(action)\(detail)", desc)
            }
        case "read_image":
            if let val = extractPartialStringValue("path", from: json) {
                return ("Reading image \(val)...", desc)
            }
        default:
            break
        }
        return (nil, desc)
    }

    /// Extract a partial string value for a key from potentially incomplete JSON.
    nonisolated private func extractPartialStringValue(_ key: String, from json: String) -> String? {
        let utf8 = json.utf8
        let keyBytes = Array(key.utf8)
        let n = utf8.count
        let patternLen = keyBytes.count + 3
        guard n >= patternLen + 1 else { return nil }

        let bytes = Array(utf8)
        let count = bytes.count
        var i = 0
        let limit = count - patternLen
        outer: while i <= limit {
            guard let q = bytes[i...].firstIndex(of: 0x22) else { return nil }
            i = q + 1
            if i + keyBytes.count + 2 > count { return nil }
            for k in 0..<keyBytes.count {
                if bytes[i + k] != keyBytes[k] { continue outer }
            }
            guard bytes[i + keyBytes.count] == 0x22, bytes[i + keyBytes.count + 1] == 0x3A else { continue outer }
            var j = i + keyBytes.count + 2
            while j < count, bytes[j] == 0x20 { j += 1 }
            guard j < count, bytes[j] == 0x22 else { return nil }
            j += 1
            return decodeJSONStringContent(bytes: bytes, start: j)
        }
        return nil
    }

    /// Decode JSON string content starting at `start` (just past the opening quote) up to the first
    /// unescaped `"` (or end-of-buffer for streaming partials).
    nonisolated private func decodeJSONStringContent(bytes: [UInt8], start: Int) -> String {
        let count = bytes.count
        var out = [UInt8]()
        out.reserveCapacity(count - start)
        var i = start
        while i < count {
            let b = bytes[i]
            if b == 0x22 {
                break
            }
            if b == 0x5C {
                i += 1
                if i >= count { break }
                switch bytes[i] {
                case 0x6E: out.append(0x0A)
                case 0x74: out.append(0x09)
                case 0x72: out.append(0x0D)
                case 0x22: out.append(0x22)
                case 0x5C: out.append(0x5C)
                case 0x2F: out.append(0x2F)
                case 0x62: out.append(0x08)
                case 0x66: out.append(0x0C)
                case 0x75:
                    if i + 4 < count {
                        if let scalar = parseHex4(bytes: bytes, offset: i + 1) {
                            if scalar >= 0xD800 && scalar <= 0xDBFF, i + 10 < count, bytes[i+5] == 0x5C, bytes[i+6] == 0x75,
                               let low = parseHex4(bytes: bytes, offset: i + 7),
                               low >= 0xDC00 && low <= 0xDFFF {
                                let combined = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                                if let u = Unicode.Scalar(combined) {
                                    appendUTF8(&out, u)
                                }
                                i += 10
                                continue
                            } else if let u = Unicode.Scalar(scalar) {
                                appendUTF8(&out, u)
                            }
                            i += 4
                        } else {
                            out.append(0x5C); out.append(0x75)
                        }
                    } else {
                        return String(decoding: out, as: UTF8.self)
                    }
                default:
                    out.append(0x5C); out.append(bytes[i])
                }
                i += 1
                continue
            }
            out.append(b)
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    nonisolated private func parseHex4(bytes: [UInt8], offset: Int) -> UInt32? {
        var v: UInt32 = 0
        for k in 0..<4 {
            let b = bytes[offset + k]
            let d: UInt32
            switch b {
            case 0x30...0x39: d = UInt32(b - 0x30)
            case 0x41...0x46: d = UInt32(b - 0x41 + 10)
            case 0x61...0x66: d = UInt32(b - 0x61 + 10)
            default: return nil
            }
            v = (v << 4) | d
        }
        return v
    }

    nonisolated private func appendUTF8(_ out: inout [UInt8], _ scalar: Unicode.Scalar) {
        let v = scalar.value
        if v < 0x80 {
            out.append(UInt8(v))
        } else if v < 0x800 {
            out.append(UInt8(0xC0 | (v >> 6)))
            out.append(UInt8(0x80 | (v & 0x3F)))
        } else if v < 0x10000 {
            out.append(UInt8(0xE0 | (v >> 12)))
            out.append(UInt8(0x80 | ((v >> 6) & 0x3F)))
            out.append(UInt8(0x80 | (v & 0x3F)))
        } else {
            out.append(UInt8(0xF0 | (v >> 18)))
            out.append(UInt8(0x80 | ((v >> 12) & 0x3F)))
            out.append(UInt8(0x80 | ((v >> 6) & 0x3F)))
            out.append(UInt8(0x80 | (v & 0x3F)))
        }
    }

    /// Format byte count into a human-readable string.
    nonisolated func formatBytes(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        let mb = kb / 1024.0
        return String(format: "%.1f MB", mb)
    }

    /// Parse a single string parameter from tool JSON.
    private func parseStringParam(_ key: String, from json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return dict[key] as? String
    }

    /// Parse tool use JSON into command, optional timeout, and optional delay.
    func parseToolInput(from json: String) -> (command: String, timeout: TimeInterval, delay: TimeInterval) {
        guard let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let command = dict["command"] as? String else {
            return ("", defaultCommandTimeout, 0)
        }
        let timeout = (dict["timeout"] as? NSNumber).map { TimeInterval($0.doubleValue) } ?? defaultCommandTimeout
        let delay = (dict["delay"] as? NSNumber).map { TimeInterval($0.doubleValue) } ?? 0
        return (command, timeout, delay)
    }

}
