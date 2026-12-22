import Foundation

/// Determines offload / compact / exhausted thresholds based on model context window size.
struct ContextPolicy {
    /// Tokens used must exceed this to trigger auto-offload. 0 = offload disabled.
    let offloadThreshold: Int
    /// Target token count after offloading. 0 = offload everything eligible.
    let offloadTarget: Int
    /// Tokens used must exceed this to trigger auto-compact. 0 = auto-compact disabled.
    let compactThreshold: Int
    /// When true, reaching the limit shows "start new session / clear" instead of compact.
    let exhaustedOnly: Bool
    /// Whether user-initiated manual compact is allowed.
    let manualCompactAllowed: Bool

    /// A user-chosen group cap is not the same thing as a model's native window, and the tier table below
    /// only makes sense for the latter.
    init(contextWindow: Int, isUserCap: Bool = false) {
        if isUserCap {
            offloadThreshold = Int(Double(contextWindow) * 0.70)
            offloadTarget = Int(Double(contextWindow) * 0.55)
            compactThreshold = Int(Double(contextWindow) * 0.85)
            exhaustedOnly = false
            manualCompactAllowed = true
            return
        }
        if contextWindow < 32_000 {
            offloadThreshold = 0
            offloadTarget = 0
            compactThreshold = 0
            exhaustedOnly = true
            manualCompactAllowed = false
        } else if contextWindow < 64_000 {
            offloadThreshold = contextWindow - 10_000
            offloadTarget = contextWindow - 15_000
            compactThreshold = 0
            exhaustedOnly = true
            manualCompactAllowed = true
        } else if contextWindow < 128_000 {
            offloadThreshold = contextWindow - 20_000
            offloadTarget = contextWindow - 30_000
            compactThreshold = contextWindow - 10_000
            exhaustedOnly = false
            manualCompactAllowed = true
        } else {
            offloadThreshold = contextWindow - 40_000
            offloadTarget = contextWindow - 60_000
            compactThreshold = contextWindow - 20_000
            exhaustedOnly = false
            manualCompactAllowed = true
        }
    }

    // MARK: - Pre-send Check

    /// Pre-send context check result.
    enum CheckResult {
        /// Context is fine, proceed normally.
        case ok
        /// Context is near capacity - auto-compact before sending.
        case needsCompact
        /// Context is exhausted - prompt user to start new session or clear chat.
        case exhausted
    }

    /// Evaluate current token usage against policy thresholds.
    func check(estimatedTokens: Int, contextWindow: Int) -> CheckResult {
        if compactThreshold > 0, estimatedTokens >= compactThreshold {
            return .needsCompact
        }

        if contextWindow > 0, estimatedTokens >= contextWindow {
            return manualCompactAllowed ? .needsCompact : .exhausted
        }

        if exhaustedOnly {
            let exhaustedThreshold = offloadThreshold > 0
                ? offloadThreshold
                : Int(Double(contextWindow) * 0.90)
            if estimatedTokens >= exhaustedThreshold {
                return .exhausted
            }
        }

        return .ok
    }

    /// Whether auto-offload should trigger at the given token count.
    func shouldOffload(estimatedTokens: Int) -> Bool {
        offloadThreshold > 0 && estimatedTokens >= offloadThreshold
    }

    /// What the agent loop does with its next request (see `inLoopStep`).
    enum InLoopStep: Equatable {
        /// Under the compact line - send.
        case proceed
        /// Compact in place, then re-check.
        case compact
        /// Compaction can do no more, but the request fits the window - send.
        case sendWithinWindow
        /// Over the window only by the calibrated extrapolation - send once for the provider to decide.
        case sendUncalibratedOnce
        /// Does not fit and nothing left to try.
        case stop
    }

    /// Exclusive input boundary with room for the output floor used by dynamicMaxTokens.
    static func lastResortInputBoundary(window: Int, maxOutput: Int) -> Int {
        guard window > 0 else { return 0 }
        let minimumOutput = min(1024, max(1, maxOutput))
        return max(1, window - minimumOutput + 1)
    }

    /// The in-loop guard's decision table, shared with Android `ContextPolicy.inLoopStep`.
    static func inLoopStep(verdict: CheckResult, measured: Int, rawTokens: Int, window: Int,
                           canCompact: Bool, ratio: Double, uncalibratedSendUsed: Bool) -> InLoopStep {
        switch verdict {
        case .ok: return .proceed
        case .exhausted: return .stop
        case .needsCompact:
            if canCompact { return .compact }
            if window <= 0 || measured < window { return .sendWithinWindow }
            if !uncalibratedSendUsed, ratio > 1.0, rawTokens < window { return .sendUncalibratedOnce }
            return .stop
        }
    }
}

// MARK: - Outbound context measurement [T-ctx-measure-outbound]

/// Sizes the request that is ABOUT to be sent, so every capacity decision (compact, offload,
/// `max_tokens`) judges the context the model will actually receive - not the size of some earlier
/// request.
enum ContextSizeMeter {

    /// Token estimate for a string, by character class.
    static func estimateTokens(_ text: String) -> Int {
        var letters = 0, digits = 0, asciiOther = 0, nonASCII = 0
        var copy = text
        copy.withUTF8 { bytes in
            for b in bytes {
                if b >= 0x80 {
                    if b & 0xC0 != 0x80 { nonASCII += 1 }
                } else if (b >= 65 && b <= 90) || (b >= 97 && b <= 122) {
                    letters += 1
                } else if b >= 48 && b <= 57 {
                    digits += 1
                } else {
                    asciiOther += 1
                }
            }
        }
        let tokens = Double(letters) / 4.5 + Double(digits) / 2.0
            + Double(asciiOther) * 0.35 + Double(nonASCII)
        return Int(tokens.rounded(.up))
    }

    // MARK: Wire framing [T-ctx-count-wire-framing]

    /// `{"role":"user","content":""}`.
    static let perMessageOverhead = 8
    /// `"tool_calls":[{"id":"","type":"function","function":{"name":"","arguments":""}}]`.
    static let perToolUseOverhead = 22
    /// What a tool message adds to a plain one: `"tool_call_id":""`.
    static let perToolResultOverhead = 6
    /// `"reasoning_content":""` on an assistant turn, sent even when empty.
    static let reasoningFieldOverhead = 6

    /// Extra tokens a string costs once it is a JSON string value: each quote, backslash and control
    /// character gains a backslash.
    static func wireEscapeTokens(_ text: String) -> Int {
        var escaped = 0
        var copy = text
        copy.withUTF8 { bytes in
            for b in bytes where b == 0x22 || b == 0x5C || b == 0x0A || b == 0x0D || b == 0x09 { escaped += 1 }
        }
        return Int((Double(escaped) * 0.35).rounded(.up))
    }

    /// A string as it is sent: its tokens plus its escaping.
    static func estimateWireTokens(_ text: String) -> Int {
        text.isEmpty ? 0 : estimateTokens(text) + wireEscapeTokens(text)
    }

    static func estimateTokens(_ part: AgentContentPart) -> Int {
        switch part {
        case .text(let text):
            return estimateWireTokens(text)
        case .toolUse(let id, let name, let input, _):
            var total = estimateTokens(name) + estimateTokens(id) + perToolUseOverhead
            if let data = try? JSONSerialization.data(withJSONObject: input),
               let json = String(data: data, encoding: .utf8) {
                total += estimateWireTokens(json)
            }
            return total
        case .toolResult(let id, _, let content, _, let imageData, _, _, _, _):
            var total = estimateWireTokens(content) + estimateTokens(id) + perToolResultOverhead
            if let imageData { total += imageTokens(imageData) }
            return total
        case .imageData(let data, _, _):
            return imageTokens(data)
        }
    }

    /// Bumped whenever the estimate starts counting something it did not before.
    static let estimatorVersion = 3

    /// `includeReasoning`: also count each assistant turn's `reasoningContent`, which Chat Completions (and
    /// the Anthropic compat-proxy path) send back on every past turn.
    static func estimateTokens(_ messages: [AgentMessage], includeReasoning: Bool = false) -> Int {
        messages.reduce(0) { $0 + estimateTokens(message: $1, includeReasoning: includeReasoning) }
    }

    /// Persisted messages are cached: without it every measurement re-scans the whole history, several
    /// times per iteration.
    static func estimateTokens(message msg: AgentMessage, includeReasoning: Bool = false) -> Int {
        let reasoning = includeReasoning && msg.role == .assistant ? (msg.reasoningContent ?? "") : ""
        let echoesField = includeReasoning && msg.role == .assistant && msg.reasoningContent != nil
        guard let id = msg.dbMessageId else { return uncachedEstimate(msg, reasoning: reasoning, echoesField: echoesField) }
        var shape = "\(id)|\(msg.parts.count)"
        if includeReasoning { shape += "|R\(reasoning.utf8.count)\(echoesField ? "f" : "")" }
        for part in msg.parts {
            switch part {
            case .text(let t): shape += "|t\(t.utf8.count)"
            case .toolUse(_, _, let input, let offloaded): shape += "|u\(input.count)/\(argumentFingerprint(input))\(offloaded ? "o" : "")"
            case .toolResult(_, _, let content, _, let img, _, _, _, _): shape += "|r\(content.utf8.count)/\(img?.count ?? 0)"
            case .imageData(let d, _, _): shape += "|i\(d.count)"
            }
        }
        let key = shape as NSString
        if let hit = messageEstimateCache.object(forKey: key) { return hit.intValue }
        let tokens = uncachedEstimate(msg, reasoning: reasoning, echoesField: echoesField)
        messageEstimateCache.setObject(NSNumber(value: tokens), forKey: key)
        return tokens
    }

    /// Cheap stand-in for "did an argument change": the total length of the top-level string values.
    static func argumentFingerprint(_ input: [String: Any]) -> Int {
        var total = 0
        for value in input.values { if let s = value as? String { total += s.utf8.count } }
        return total
    }

    private static let messageEstimateCache: NSCache<NSString, NSNumber> = {
        let c = NSCache<NSString, NSNumber>()
        c.countLimit = 20_000
        return c
    }()

    private static func uncachedEstimate(_ msg: AgentMessage, reasoning: String, echoesField: Bool) -> Int {
        perMessageOverhead + msg.parts.reduce(0) { $0 + estimateTokens($1) }
            + estimateWireTokens(reasoning) + (echoesField ? reasoningFieldOverhead : 0)
    }

    /// System prompt plus tool schemas - the part of every request that the history-only estimate used to
    /// leave out entirely.
    static func estimateFixedTokens(systemPrompt: String, tools: [AgentToolDefinition]) -> Int {
        var total = estimateTokens(systemPrompt)
        for tool in tools {
            total += estimateTokens(tool.name) + estimateTokens(tool.description) + 10
            for (name, param) in tool.parameters {
                total += estimateTokens(name) + estimateTokens(param.description) + 4
                if let schema = param.schema { total += estimateTokens(schema.estimationText) + 8 }
                if let values = param.enumValues {
                    total += values.reduce(0) { $0 + estimateTokens($1) + 1 }
                }
            }
        }
        return total
    }

    // MARK: Calibration

    /// Bounds on reported / estimated.
    static let calibrationRange: ClosedRange<Double> = 0.8...8.0

    /// Ratio of what the provider counted to what the implementation estimated for the same request, or nil
    /// when either side is missing.
    static func calibrationRatio(reported: Int, estimated: Int) -> Double? {
        guard reported > 0, estimated > 0 else { return nil }
        let raw = Double(reported) / Double(estimated)
        return min(max(raw, calibrationRange.lowerBound), calibrationRange.upperBound)
    }

    static func calibrated(_ estimated: Int, ratio: Double) -> Int {
        Int((Double(estimated) * ratio).rounded(.up))
    }

    /// Applied when the current model has no calibration of its own and the implementation are borrowing
    /// another model's ratio.
    static let uncalibratedModelMargin = 1.2

    /// Where `ratio(for:known:lastLearned:)` got its answer, for logs.
    static func ratioSource(for modelId: String?, known: [String: Double], lastLearned: Double?) -> String {
        if let modelId, known[modelId] != nil { return "own" }
        return lastLearned == nil ? "default" : "borrowed"
    }

    // MARK: Smoothing [T-ctx-ratio-smoothing]

    /// Share of the gap closed per sample when a new sample says the ratio should come DOWN.
    static let calibrationFallRate = 0.3

    /// Fold one sample into a model's ratio - an asymmetric weighted average.
    static func smoothed(previous: Double?, sample: Double) -> Double {
        guard let previous else { return sample }
        if sample >= previous { return sample }
        return previous + calibrationFallRate * (sample - previous)
    }

    /// The ratio to judge `modelId` by: its own if it has one; otherwise the most recently learned ratio
    /// (any model) with the margin above; otherwise 1.0 for a session that has never reported usage.
    static func ratio(for modelId: String?, known: [String: Double], lastLearned: Double?) -> Double {
        if let modelId, let own = known[modelId] { return own }
        guard let lastLearned else { return 1.0 }
        return min(max(lastLearned, 1.0) * uncalibratedModelMargin, calibrationRange.upperBound)
    }

    // MARK: Provider rejections

    /// Phrases providers use to refuse an over-length request.
    static let overflowMarkers = [
        "maximum context length", "context length exceeded", "context_length_exceeded",
        "reduce the length of the messages", "too many tokens", "prompt is too long",
        "request too large", "exceeds the maximum", "input is too long",
        "exceeds the context window", "input exceeds the context",
        "exceed context limit",
        "上下文长度", "超出最大长度", "内容过长",
    ]

    /// Whether an error text is a context-length rejection.
    private static let statusCodeRegex = try? NSRegularExpression(pattern: #"\[(\d{3})\]"#)
    private static let tokenRegex = try? NSRegularExpression(pattern: #"\d{4,}"#)

    static func isContextOverflow(_ text: String) -> Bool {
        let lower = text.lowercased()
        let codes = Self.statusCodeRegex?
            .matches(in: lower, range: NSRange(lower.startIndex..., in: lower))
            .compactMap { Range($0.range(at: 1), in: lower).flatMap { Int(lower[$0]) } } ?? []
        if !codes.isEmpty && !codes.contains(where: { $0 == 400 || $0 == 413 }) { return false }
        let hits = overflowMarkers.filter { lower.contains($0) }
        if lower.contains("bytes") {
            return hits.contains { !Self.byteAmbiguousMarkers.contains($0) }
        }
        return !hits.isEmpty
    }

    /// Markers that a byte-size rejection also matches.
    static let byteAmbiguousMarkers: Set<String> = ["exceeds the maximum", "request too large"]

    /// The token count the provider says the rejected request had, when its message states one.
    static func requestedTokens(inOverflowMessage text: String) -> Int? {
        let cleaned = text.replacingOccurrences(of: #"(?<=\d),(?=\d{3})"#, with: "", options: .regularExpression)
        let range = NSRange(cleaned.startIndex..., in: cleaned)
        let values = Self.tokenRegex?.matches(in: cleaned, range: range).compactMap {
            Range($0.range, in: cleaned).flatMap { Int(cleaned[$0]) }
        } ?? []
        return values.filter { $0 >= 1000 }.max()
    }

    /// Ratio after a rejection: the provider's stated count ÷ our estimate of the same request when it gave
    /// one; otherwise just enough to put that request at the window.
    static func ratioAfterOverflow(current: Double, estimated: Int, requested: Int?, window: Int) -> Double {
        guard estimated > 0 else { return current }
        let plausible = requested.flatMap { r -> Int? in
            guard window > 0 else { return r }
            return (Double(r) >= Double(window) * 0.9 && Double(r) <= Double(window) * 4) ? r : nil
        }
        let target = plausible.map(Double.init) ?? Double(max(window, 1)) * 1.02
        let implied = target / Double(estimated)
        return min(max(current, implied), calibrationRange.upperBound)
    }

    // MARK: Session calibration: replay and reload

    /// One persisted (report, estimate) pair - an assistant turn's usage.
    struct CalibrationSample: Equatable {
        let reported: Int, estimated: Int, fixedTokens: Int, modelId: String?
        var estimatorVersion: Int? = nil

        /// Whether `estimated` is comparable with what the estimator returns now.
        var isCurrent: Bool { (estimatorVersion ?? 1) >= ContextSizeMeter.estimatorVersion }
    }

    /// A session's calibration: per-model ratios, the newest learned one, and the fixed share.
    struct CalibrationState: Equatable {
        var ratios: [String: Double] = [:]
        var lastLearned: Double? = nil
        var fixedTokens = 0
        var samples = 0

        /// Reloading the same session keeps what was learned in memory: a ratio raised by a rejection exists
        /// nowhere else (a rejected request stamps no pair), and in-memory values are never older than the
        /// transcript's.
        func carryingOver(_ learned: CalibrationState) -> CalibrationState {
            var merged = self
            merged.ratios.merge(learned.ratios) { _, inMemory in inMemory }
            if let last = learned.lastLearned { merged.lastLearned = last }
            if learned.fixedTokens > 0 { merged.fixedTokens = learned.fixedTokens }
            return merged
        }
    }

    /// Rebuild calibration from persisted samples in conversation order, through the same `smoothed` rule
    /// the live path uses.
    static func replayCalibration(_ samples: [CalibrationSample]) -> CalibrationState {
        var state = CalibrationState()
        for s in samples {
            guard s.isCurrent else { continue }
            guard let sample = calibrationRatio(reported: s.reported, estimated: s.estimated) else { continue }
            state.samples += 1
            if let model = s.modelId {
                let updated = smoothed(previous: state.ratios[model], sample: sample)
                state.ratios[model] = updated
                state.lastLearned = updated
            } else {
                state.lastLearned = sample
            }
            state.fixedTokens = s.fixedTokens
        }
        return state
    }

    /// How many leading warm-up messages to drop so that warm-up + `restTokens` is under `budget`.
    static func warmUpDrop(sizes: [Int], startsTurn: [Bool], restTokens: Int, budget: Int) -> Int {
        precondition(sizes.count == startsTurn.count)
        var total = sizes.reduce(0, +)
        var drop = 0
        while drop < sizes.count, total + restTokens >= budget {
            total -= sizes[drop]; drop += 1
            while drop < sizes.count, !startsTurn[drop] { total -= sizes[drop]; drop += 1 }
        }
        return drop
    }

    // MARK: Images

    /// `countImageTokens` decodes the image to read its dimensions, and the measurement runs several times
    /// per loop iteration, so results are cached by a cheap content fingerprint.
    private static let imageTokenCache = NSCache<NSString, NSNumber>()

    static func imageTokens(_ data: Data) -> Int {
        let key = "\(data.count)-\(data.prefix(64).hashValue)-\(data.suffix(64).hashValue)" as NSString
        if let cached = imageTokenCache.object(forKey: key) { return cached.intValue }
        let tokens = BPETokenizer.shared.countImageTokens(data)
        imageTokenCache.setObject(NSNumber(value: tokens), forKey: key)
        return tokens
    }
}

// MARK: - Trim ladder [T-ctx-trim-ladder]

/// Brings an outbound history down to a safe watermark by trimming in order of cost, re-measuring every
/// candidate and taking the least that fits.
enum ContextTrimPlanner {

    // MARK: Watermarks

    enum Mode: String { case normal = "NORMAL", tight = "TIGHT", unusable = "UNUSABLE" }

    /// All values in measured (calibrated) tokens.
    struct Watermarks: Equatable {
        let window: Int, fixed: Int, reserve: Int, hard: Int, usable: Int, trigger: Int, target: Int
        let mode: Mode
    }

    static let triggerShare = 0.90
    static let targetShare = 0.50
    /// Ceiling of the ratio applied to the fixed share (system prompt + tool schemas).
    static let fixedRatioMax = 1.5

    /// Watermarks from the space history can really use: the window minus the output reserve minus the
    /// fixed share.
    static func watermarks(window: Int, fixed: Int, maxOutput: Int) -> Watermarks? {
        guard window > 0 else { return nil }
        let reserve = min(max(maxOutput, 1), max(4096, Int(Double(window) * 0.15)))
        let hard = window - reserve
        let usable = hard - fixed
        let trigger = fixed + Int(Double(usable) * triggerShare)
        let target = fixed + Int(Double(usable) * targetShare)
        let mode: Mode
        if usable <= 0 { mode = .unusable }
        else if usable < max(8192, Int(Double(window) * 0.25)) { mode = .tight }
        else { mode = .normal }
        return Watermarks(window: window, fixed: fixed, reserve: reserve, hard: hard, usable: usable,
                          trigger: trigger, target: target, mode: mode)
    }

    /// Where a re-plan starts: the tier's explicit compaction line when it has one, but never above the
    /// watermark trigger (fixed + 0.9 x usable), which itself sits below the hard line.
    static func trigger(policyLine: Int?, watermarks wm: Watermarks) -> Int {
        guard let policyLine, policyLine > 0 else { return wm.trigger }
        return min(policyLine, wm.trigger)
    }

    /// Whether a frozen plan made for `planWindow` still belongs to the window the next request is judged
    /// by.
    static func planFitsWindow(planWindow: Int?, window: Int) -> Bool {
        planWindow == window
    }

    /// Whether a re-plan that was not allowed to collapse recovered so little that the next level - a model
    /// summary, or collapse-first - is due now: it ended above the midpoint between target and trigger,
    /// i.e.
    static func shouldEscalate(after: Int, target: Int, trigger: Int) -> Bool {
        after > target && after > (target + trigger) / 2
    }

    // MARK: Collapse-first and sticky collapse [T-ctx-trim-collapse-first]

    /// Size assumed for a model summary when a compaction is simulated.
    static let simulatedSummaryTokens = 3_000

    /// Whether a model summary would free less than half of what the request must lose to reach the target
    /// - in which case its model call is not worth paying before the ladder has tried collapsing.
    static func summaryFreesLittle(gain: Int, measured: Int, target: Int) -> Bool {
        gain < (measured - target) / 2
    }

    /// Where collapse was last allowed.
    struct CollapseUnlock: Equatable {
        let sessionId: String?
        let markerId: String?

        func holds(sessionId: String?, markerId: String?) -> Bool {
            self.sessionId == sessionId && self.markerId == markerId
        }
    }

    /// Whether this re-plan may collapse, given what was asked, the window mode and an earlier unlock.
    static func collapseAllowed(requested: Bool, tight: Bool, unlock: CollapseUnlock?,
                                sessionId: String?, markerId: String?) -> Bool {
        requested || tight || (unlock?.holds(sessionId: sessionId, markerId: markerId) ?? false)
    }

    /// The fixed share in measured tokens, with the ratio capped (see `fixedRatioMax`).
    static func calibratedFixed(_ fixedEstimate: Int, ratio: Double) -> Int {
        ContextSizeMeter.calibrated(fixedEstimate, ratio: min(ratio, fixedRatioMax))
    }

    /// Stop as "context full" only when the trimmed request is over the hard line by BOTH the calibrated
    /// size and the raw estimate.
    static func isOverHard(calibrated: Int, raw: Int, hard: Int) -> Bool {
        calibrated > hard && raw > hard
    }

    // MARK: Plan state

    /// Prefix of a cut-off that INCLUDES the named iteration.
    static let through = "<="

    /// Each field names where that level stops: the key of the first iteration not affected, or `through` +
    /// the key of the last one affected. nil = level off.
    struct State: Equatable, CustomStringConvertible {
        var reasoningBefore: String? = nil
        var shrinkBefore: String? = nil
        var skeletonBefore: String? = nil
        var collapseBefore: String? = nil

        var isEmpty: Bool {
            reasoningBefore == nil && shrinkBefore == nil && skeletonBefore == nil && collapseBefore == nil
        }
        var description: String {
            func s(_ k: String?) -> String { k.map { String($0.prefix(14)) } ?? "-" }
            return "L1<\(s(reasoningBefore)) L2L3<\(s(shrinkBefore)) SK<\(s(skeletonBefore)) L4<\(s(collapseBefore))"
        }
    }

    /// `reasoningFloor`: newest iterations whose reasoning L1 never empties (1 normally - the reasoning
    /// behind the step in flight; 0 on a tight window).
    struct Options: Equatable {
        var stripReasoning: Bool
        var reasoningFloor = 1
        var keepRecentIterations = 3
        var allowCollapse = false
    }

    struct Result {
        let state: State
        let messages: [AgentMessage]
        let before: Int, after: Int, target: Int
        let steps: [String]
        var reachedTarget: Bool { after <= target }
    }

    /// Writes `content` to disk and returns its guest path, or nil when it could not.
    typealias Offloader = (_ content: String, _ toolId: String, _ toolName: String) -> String?

    static let shrinkChars = 2_000
    static let skeletonChars = 200
    static let indexMaxLines = 60

    // MARK: Iterations

    /// One iteration: an assistant message plus the user-role messages that carry ITS tool results.
    struct Iteration: Equatable {
        let key: String
        let assistantIdx: Int
        let carrierIdx: [Int]
        let pinned: Bool
    }

    static func toolUseIds(_ m: AgentMessage) -> [String] {
        m.parts.compactMap { if case .toolUse(let id, _, _, _) = $0 { return id }; return nil }
    }

    static func iterations(_ messages: [AgentMessage]) -> [Iteration] {
        var out: [Iteration] = []
        var i = 0
        while i < messages.count {
            let m = messages[i]
            guard m.role == .assistant else { i += 1; continue }
            let ids = toolUseIds(m)
            let idSet = Set(ids)
            let key = ids.first ?? "msg:\(m.dbMessageId ?? "\(i)")"
            var carriers: [Int] = []
            var pinned = false
            var j = i + 1
            while !idSet.isEmpty, j < messages.count {
                let c = messages[j]
                guard c.role == .user else { break }
                var hasOwnResult = false, hasOther = false
                for part in c.parts {
                    if case .toolResult(let id, _, _, _, _, _, _, _, _) = part {
                        if idSet.contains(id) { hasOwnResult = true }
                    } else {
                        hasOther = true
                    }
                }
                guard hasOwnResult else { break }
                carriers.append(j)
                if hasOther { pinned = true }
                j += 1
            }
            out.append(Iteration(key: key, assistantIdx: i, carrierIdx: carriers, pinned: pinned))
            i = max(i + 1, j)
        }
        return out
    }

    /// Position of `key` among `its`; nil when a stored key no longer exists.
    private static func cut(_ key: String?, _ its: [Iteration]) -> Int? {
        guard let key else { return 0 }
        if key.hasPrefix(through) {
            let k = String(key.dropFirst(through.count))
            return its.firstIndex { $0.key == k }.map { $0 + 1 }
        }
        return its.firstIndex { $0.key == key }
    }

    /// Key that affects iterations [0, n) of `its` - and no iteration added later.
    static func keyFor(_ n: Int, _ its: [Iteration]) -> String? {
        guard n > 0, let last = its.last else { return nil }
        return n >= its.count ? through + last.key : its[n].key
    }

    // MARK: Apply

    /// Re-applies `state`; nil when one of its keys is gone (the caller re-plans).
    static func apply(_ messages: [AgentMessage], state: State, offloader: Offloader) -> [AgentMessage]? {
        if state.isEmpty { return messages }
        let its = iterations(messages)
        guard let rB = cut(state.reasoningBefore, its), let shB = cut(state.shrinkBefore, its),
              let skB = cut(state.skeletonBefore, its), let cB = cut(state.collapseBefore, its) else { return nil }

        var iterOf: [Int: Int] = [:]
        for (n, it) in its.enumerated() {
            iterOf[it.assistantIdx] = n
            for c in it.carrierIdx { iterOf[c] = n }
        }

        var collapsed: [Iteration] = []
        var out: [AgentMessage] = []
        out.reserveCapacity(messages.count)
        var indexHostAt = -1
        for (idx, m) in messages.enumerated() {
            guard let n = iterOf[idx] else {
                out.append(m)
                if m.role == .user, collapsed.isEmpty { indexHostAt = out.count - 1 }
                continue
            }
            let it = its[n]
            if n < cB, !it.pinned {
                if idx == it.assistantIdx { collapsed.append(it) }
                continue
            }
            out.append(transform(m, n: n, rB: rB, shB: shB, skB: skB, offloader: offloader))
        }
        guard !collapsed.isEmpty else { return out }
        let index = indexText(collapsed.map { it in (messages[it.assistantIdx], it.carrierIdx.map { messages[$0] }) })
        if indexHostAt >= 0 {
            out[indexHostAt].parts.append(.text(index))
        } else {
            out.insert(AgentMessage(role: .user, parts: [.text(index)]), at: 0)
        }
        return out
    }

    private static func transform(_ m: AgentMessage, n: Int, rB: Int, shB: Int, skB: Int, offloader: Offloader) -> AgentMessage {
        var msg = m
        if n < rB, m.role == .assistant, let rc = m.reasoningContent, !rc.isEmpty {
            msg.reasoningContent = ""
        }
        let skeleton = n < skB, shrink = n < shB
        guard skeleton || shrink else { return msg }
        msg.parts = msg.parts.map { part in
            switch part {
            case .toolUse:
                let shrunk = shrink ? shortenArgs(part, limit: shrinkChars, offloader: offloader) : part
                return skeleton ? shortenArgs(shrunk, limit: skeletonChars, offloader: offloader) : shrunk
            case .toolResult:
                let shrunk = shrink ? shrinkResult(part, offloader: offloader) : part
                return skeleton ? skeletonResult(shrunk, offloader: offloader) : shrunk
            default:
                return part
            }
        }
        return msg
    }

    static func isStub(_ text: String) -> Bool { AIChatViewModel.isOffloadedStub(text) }

    /// The existing result stub, byte for byte what offloadContextIfNeeded writes.
    static func resultStub(tokens: Int, bytes: Int, path: String) -> String {
        "\(AIChatViewModel.offloadedStubPrefix) Content (~\(tokens) tokens, \(bytes) bytes) saved to: \(path)\nUse file_read tool to retrieve if needed."
    }

    private static func savedPath(in text: String) -> String? {
        guard let r = text.range(of: #"saved to: (\S+)"#, options: .regularExpression) else { return nil }
        return String(text[r].dropFirst("saved to: ".count))
    }

    private static func shrinkResult(_ part: AgentContentPart, offloader: Offloader) -> AgentContentPart {
        guard case .toolResult(let id, let name, let content, let isError, let img, let mime, let url, let imgPath, let readback) = part else { return part }
        guard content.count > shrinkChars, !isStub(content), !readback else { return part }
        let text: String
        if let path = offloader(content, id, name), !path.isEmpty {
            text = resultStub(tokens: ContextSizeMeter.estimateTokens(content), bytes: content.utf8.count, path: path)
        } else {
            let keep = shrinkChars / 2
            text = String(content.prefix(keep)) + "\n… [\(content.count - keep) chars omitted from context]"
        }
        guard text.count < content.count else { return part }
        return .toolResult(id: id, name: name, content: text, isError: isError, imageData: img, imageMimeType: mime,
                           pageURL: url, imageLinuxPath: imgPath, isOffloadReadback: readback)
    }

    private static func skeletonResult(_ part: AgentContentPart, offloader: Offloader) -> AgentContentPart {
        guard case .toolResult(let id, let name, let content, let isError, let img, _, let url, _, let readback) = part else { return part }
        func noImage(_ text: String) -> AgentContentPart {
            .toolResult(id: id, name: name, content: text, isError: isError, imageData: nil, imageMimeType: nil,
                        pageURL: url, imageLinuxPath: nil, isOffloadReadback: readback)
        }
        if content.count <= skeletonChars + 100, img == nil { return part }
        if isStub(content) { return img == nil ? part : noImage(content) }
        let path = readback ? nil : offloader(content, id, name)
        let first = content.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix(AIChatViewModel.offloadedStubPrefix) }
            .map { String($0.prefix(skeletonChars)) } ?? ""
        let location = (path?.isEmpty == false) ? "full output: \(path!)" : "full output kept in the chat history"
        let image = img != nil ? " (image omitted)" : ""
        let text = "\(first)\n[shortened for context\(image); \(location)]"
        if text.count >= content.count { return img == nil ? part : noImage(content) }
        return noImage(text)
    }

    /// The notice for an argument shortened without a disk copy.
    static func shortenedArgumentNotice(_ value: String) -> String {
        "\(AIChatViewModel.offloadedStubEnvelope)\n\(AIChatViewModel.offloadedStubNoticeTag) Argument shortened for context "
            + "(\(value.count) chars). NOT the real value - never reuse it. Starts with: «\(value.prefix(120))»\n</system-reminder>"
    }

    private static func shortenArgs(_ part: AgentContentPart, limit: Int, offloader: Offloader) -> AgentContentPart {
        guard case .toolUse(let id, let name, let input, let offloaded) = part else { return part }
        var copy = input
        var changed = false
        for key in input.keys.sorted() {
            guard let v = input[key] as? String, v.count > limit, !isStub(v) else { continue }
            let notice = shortenedArgumentNotice(v)
            guard notice.count < v.count else { continue }
            var replacement = notice
            if limit >= shrinkChars, let path = offloader(v, id, "args-\(name)"), !path.isEmpty {
                replacement = AIChatViewModel.offloadedStubNotice(tokens: ContextSizeMeter.estimateTokens(v),
                                                                  bytes: v.utf8.count, linuxPath: path)
            }
            guard replacement.count < v.count else { continue }
            copy[key] = replacement
            changed = true
        }
        _ = offloaded
        return changed ? .toolUse(id: id, name: name, input: copy, isOffloadedArgument: true) : part
    }

    /// Index of collapsed iterations: the newest `indexMaxLines` listed, the rest counted.
    static func indexText(_ collapsed: [(AgentMessage, [AgentMessage])]) -> String {
        var lines: [String] = []
        var counts: [(name: String, count: Int)] = []
        for (n, pair) in collapsed.enumerated() {
            let (asst, carriers) = pair
            var results: [String: (content: String, isError: Bool)] = [:]
            for c in carriers {
                for p in c.parts {
                    if case .toolResult(let id, _, let content, let isError, _, _, _, _, _) = p { results[id] = (content, isError) }
                }
            }
            var hadUse = false
            for p in asst.parts {
                guard case .toolUse(let id, let name, let input, _) = p else { continue }
                hadUse = true
                if let i = counts.firstIndex(where: { $0.name == name }) { counts[i].count += 1 } else { counts.append((name, 1)) }
                let rawTitle = (input["tool_title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (input["title"] as? String) ?? ""
                let title = String(rawTitle.prefix(60))
                let r = results[id]
                let status = r == nil ? "no result" : (r!.isError ? "error" : "ok")
                let path = r.flatMap { savedPath(in: $0.content) }
                lines.append("#\(n + 1) \(name)\(title.isEmpty ? "" : " «\(title)»") → \(status)\(path.map { " (\($0))" } ?? "")")
            }
            if !hadUse {
                let note = asst.parts.compactMap { p -> String? in if case .text(let t) = p { return t }; return nil }.joined(separator: " ")
                let first = note.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
                if !first.trimmingCharacters(in: .whitespaces).isEmpty { lines.append("#\(n + 1) note: \(first.prefix(100))") }
            }
        }
        let shown = lines.suffix(indexMaxLines)
        let hidden = lines.count - shown.count
        var s = "\(AIChatViewModel.offloadedStubEnvelope)\n"
        s += "[Psyche context] \(collapsed.count) earlier step(s) of this task were collapsed to save context. "
        s += "Their full records stay in the chat history; large outputs are on disk at the paths shown. "
        s += "Do not redo a step listed as ok - read its output path if you need the details.\n"
        s += "Tool calls collapsed: \(counts.map { "\($0.name) \($0.count)" }.joined(separator: ", "))\n"
        if hidden > 0 { s += "(\(hidden) older line(s) not listed)\n" }
        for l in shown { s += l + "\n" }
        s += "</system-reminder>"
        return s
    }

    // MARK: Plan

    /// Cheapest level first.
    static func plan(_ messages: [AgentMessage], target: Int, options: Options,
                     measure: ([AgentMessage]) -> Int, offloader: Offloader) -> Result {
        let its = iterations(messages)
        let before = measure(messages)
        var steps: [String] = []
        if before <= target || its.isEmpty {
            return Result(state: State(), messages: messages, before: before, after: before, target: target, steps: steps)
        }

        let older = max(its.count - min(max(options.keepRecentIterations, 0), its.count), 0)
        let labels = ["L1", "L2L3", "SK", "L4"]
        let maxExtent = [
            options.stripReasoning ? max(its.count - max(options.reasoningFloor, 0), 0) : 0,
            older, older,
            options.allowCollapse ? older : 0,
        ]
        func stateOf(_ ext: [Int]) -> State {
            State(reasoningBefore: keyFor(ext[0], its), shrinkBefore: keyFor(ext[1], its),
                  skeletonBefore: keyFor(ext[2], its), collapseBefore: keyFor(ext[3], its))
        }
        var memo: [[Int]: ([AgentMessage], Int)] = [:]
        func eval(_ ext: [Int]) -> ([AgentMessage], Int) {
            if let hit = memo[ext] { return hit }
            let applied = apply(messages, state: stateOf(ext), offloader: offloader) ?? messages
            let value = (applied, measure(applied))
            memo[ext] = value
            return value
        }
        var extent = [0, 0, 0, 0]
        /// Smallest n in [lo, hi] for level `li` that fits, others as in `extent`; assumes hi fits.
        func smallest(_ li: Int, _ lo: Int, _ hi: Int) -> Int {
            var a = lo, b = hi
            while a < b {
                let mid = (a + b) / 2
                var e = extent; e[li] = mid
                if eval(e).1 <= target { b = mid } else { a = mid + 1 }
            }
            return b
        }

        var size = before
        var last = -1
        for li in labels.indices {
            guard maxExtent[li] > 0 else { continue }
            last = li
            var full = extent; full[li] = maxExtent[li]
            let fullSize = eval(full).1
            if fullSize >= size { continue }
            if fullSize > target {
                extent[li] = maxExtent[li]
                steps.append("\(labels[li])(n=\(extent[li])/\(its.count)):\(size - fullSize)")
                size = fullSize
                continue
            }
            extent[li] = smallest(li, 1, maxExtent[li])
            let m = eval(extent).1
            steps.append("\(labels[li])(n=\(extent[li])/\(its.count)):\(size - m)")
            size = m
            break
        }
        if size <= target, last > 0 {
            for li in (0..<last).reversed() where extent[li] != 0 {
                let was = extent[li]
                var zero = extent; zero[li] = 0
                extent[li] = eval(zero).1 <= target ? 0 : smallest(li, 0, was)
                if extent[li] == was { continue }
                let m = eval(extent).1
                steps.append("\(labels[li])-restore(n=\(extent[li])/\(its.count)):\(size - m)")
                size = m
            }
        }
        let (current, after) = eval(extent)
        return Result(state: stateOf(extent), messages: current, before: before, after: after, target: target, steps: steps)
    }
}
