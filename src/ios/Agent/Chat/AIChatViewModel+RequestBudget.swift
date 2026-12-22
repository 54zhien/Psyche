import CryptoKit
import Foundation
import ImageIO
import UIKit

private let logger = AppLogger(category: "AIChatVM")

// MARK: - Request-level image budget + Psyche paths + tool-output offload

extension AIChatViewModel {

    // MARK: - Request-level image budget

    // BEGIN RequestImageBudget
    /// One image part scoped for budget planning.
    private struct BudgetImage {
        let data: Data
        let linuxPath: String?
        let mimeType: String
    }

    /// Result of [planRequestBudget]. `droppedIds` are POSITIONS in the image list the planner was given
    /// (chronological: message index, then part index), so each image has its own id even when two are
    /// identical.
    struct RequestBudgetPlan {
        let droppedIds: Set<Int>
        let droppedPaths: [Int: String?]
        /// Both are BASE64 byte counts (wire size), matching the unit the budget is expressed in.
        let keptBytes: Int
        let elidedBytes: Int
        let droppedCount: Int
        let totalCount: Int
        /// What the gate stage did to this request's images.
        var gate = RequestGateReport()
        var mutated: Bool { droppedCount > 0 }
    }

    /// Counts from gating one request's images (log only).
    struct RequestGateReport {
        var total = 0
        /// Re-encoded to JPEG / PNG within the limits (size, format, orientation).
        var converted = 0
        /// Original bytes kept, MIME label corrected to what the bytes are.
        var relabelled = 0
        /// Not a usable image: replaced by a visible placeholder.
        var failed = 0
        var changed: Bool { converted + relabelled + failed > 0 }
    }

    /// Every image of a request through ModelImageGate, before the byte budget.
    static func gatedRequestImages(_ messages: [AgentMessage], maxImageBytes: Int? = nil)
        -> (messages: [AgentMessage], report: RequestGateReport) {
        let maxImageBytes = maxImageBytes ?? Self.rawBytesForBase64Budget(Self.kPerImageMaxBytes)
        var out = messages
        var report = RequestGateReport()
        for mi in out.indices {
            var parts = out[mi].parts
            var touched = false
            for pi in parts.indices {
                switch parts[pi] {
                case .imageData(let data, let mimeType, let linuxPath):
                    report.total += 1
                    let g = ModelImageGate.prepare(data, maxBytes: maxImageBytes)
                    switch g.kind {
                    case .original:
                        guard let mime = g.mimeType, mime != mimeType else { continue }
                        parts[pi] = .imageData(data: data, mimeType: mime, linuxPath: linuxPath)
                        report.relabelled += 1
                    case .converted:
                        parts[pi] = .imageData(data: g.data ?? data, mimeType: g.mimeType ?? "image/jpeg", linuxPath: linuxPath)
                        report.converted += 1
                    case .failed:
                        parts[pi] = .text(ModelImageGate.failurePlaceholder(reason: g.reason, linuxPath: linuxPath))
                        report.failed += 1
                    }
                    touched = true
                case .toolResult(let id, let name, let content, let isError, let imgData?, let imgMime, let pageURL, let imgLinuxPath, let isReadback):
                    report.total += 1
                    let g = ModelImageGate.prepare(imgData, maxBytes: maxImageBytes)
                    var newContent = content
                    var newData: Data? = imgData
                    var newMime = imgMime
                    switch g.kind {
                    case .original:
                        guard let mime = g.mimeType, mime != imgMime else { continue }
                        newMime = mime
                        report.relabelled += 1
                    case .converted:
                        newData = g.data ?? imgData
                        newMime = g.mimeType ?? "image/jpeg"
                        report.converted += 1
                    case .failed:
                        let placeholder = ModelImageGate.failurePlaceholder(reason: g.reason, linuxPath: imgLinuxPath)
                        newContent = content.isEmpty ? placeholder : "\(content)\n\(placeholder)"
                        newData = nil
                        newMime = nil
                        report.failed += 1
                    }
                    parts[pi] = .toolResult(
                        id: id, name: name, content: newContent, isError: isError,
                        imageData: newData, imageMimeType: newMime,
                        pageURL: pageURL, imageLinuxPath: imgLinuxPath, isOffloadReadback: isReadback
                    )
                    touched = true
                default: break
                }
            }
            if touched { out[mi].parts = parts }
        }
        return (out, report)
    }

    private static func planRequestBudget(
        _ images: [BudgetImage],
        maxBytes: Int = kRequestImageMaxBytes
    ) -> RequestBudgetPlan {
        guard !images.isEmpty else {
            return RequestBudgetPlan(droppedIds: [], droppedPaths: [:], keptBytes: 0, elidedBytes: 0, droppedCount: 0, totalCount: 0)
        }
        var dropped = Set<Int>()
        var droppedPaths: [Int: String?] = [:]
        var kept = 0
        var elided = 0
        var position = images.count
        for img in images.reversed() {
            position -= 1
            let id = position
            let effective = min(estimatedBase64Length(img.data.count), kPerImageMaxBytes)
            if kept + effective <= maxBytes {
                kept += effective
            } else {
                dropped.insert(id)
                droppedPaths[id] = img.linuxPath
                elided += effective
            }
        }
        return RequestBudgetPlan(droppedIds: dropped, droppedPaths: droppedPaths, keptBytes: kept, elidedBytes: elided, droppedCount: dropped.count, totalCount: images.count)
    }

    /// Construct the text placeholder a provider emits in place of an elided image.
    static func elidedImagePlaceholder(linuxPath: String?) -> String {
        if let p = linuxPath {
            return "[image elided to fit 25MB request budget. Original at \(p) — re-fetch with `read_image \(p)` if you need to see it.]"
        }
        return "[image elided to fit 25MB request budget. Original bytes no longer addressable; ask the user to re-attach if needed.]"
    }

    /// Lazily persist `data` under a session's `attachments/spillover/<sha1>.<ext>` directory and return
    /// the iSH-visible `/var/psyche/attachments/spillover/...` path.
    private static func ensureSpillover(_ data: Data, mimeType: String, sessionId: String,
                                        base: URL = psychePersistentBase) -> String? {
        guard !data.isEmpty else { return nil }
        let ext: String
        switch mimeType.lowercased() {
        case "image/jpeg", "image/jpg": ext = "jpg"
        case "image/png":  ext = "png"
        case "image/gif":  ext = "gif"
        case "image/webp": ext = "webp"
        case "image/heic", "image/heif": ext = "heic"
        default: ext = "bin"
        }
        let digest = Insecure.SHA1.hash(data: data)
        let sha = digest.map { String(format: "%02x", $0) }.joined()
        let attachmentsRoot = base
            .appendingPathComponent(sessionId, isDirectory: true)
            .appendingPathComponent("attachments", isDirectory: true)
            .appendingPathComponent("spillover", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: attachmentsRoot, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let file = attachmentsRoot.appendingPathComponent("\(sha).\(ext)")
        if !FileManager.default.fileExists(atPath: file.path) {
            do {
                try data.write(to: file)
            } catch {
                return nil
            }
        }
        return "/var/psyche/attachments/spillover/\(sha).\(ext)"
    }

    /// Apply the request-level image budget to a fully-resolved agent history before passing it to a
    /// provider.
    func applyRequestImageBudget(_ messages: [AgentMessage]) -> [AgentMessage] {
        guard let budgeted = Self.budgetedRequestImages(messages, sessionId: sessionId) else { return messages }
        let plan = budgeted.plan
        let mutated = budgeted.messages

        if plan.gate.changed {
            let s = ModelImageGate.stats
            logger.info("[ImageGate] request: converted=\(plan.gate.converted) relabelled=\(plan.gate.relabelled) failed=\(plan.gate.failed) of \(plan.gate.total) (cache hits=\(s.hits) misses=\(s.misses))")
        }
        guard plan.mutated else { return mutated }

        logger.info("[ImageBudget] request-level (silent): dropped=\(plan.droppedCount)/\(plan.totalCount) keptBytes=\(plan.keptBytes) elidedBytes=\(plan.elidedBytes) (base64 wire bytes, budget=\(Self.kRequestImageMaxBytes))")

        return mutated
    }

    /// The request image stage as a pure rewrite: every image through the gate (`gatedRequestImages`), then
    /// the byte budget.
    static func budgetedRequestImages(_ messages: [AgentMessage], sessionId: String?,
                                      spilloverBase: URL = psychePersistentBase,
                                      maxBytes: Int = kRequestImageMaxBytes) -> (messages: [AgentMessage], plan: RequestBudgetPlan)? {
        let gated = Self.gatedRequestImages(messages)
        let messages = gated.messages
        struct Ref { let position: Int; let msgIdx: Int; let partIdx: Int; let image: BudgetImage }
        var refs: [Ref] = []
        for (mi, msg) in messages.enumerated() {
            for (pi, part) in msg.parts.enumerated() {
                switch part {
                case .imageData(let data, let mimeType, let lp):
                    refs.append(Ref(position: refs.count, msgIdx: mi, partIdx: pi, image: BudgetImage(data: data, linuxPath: lp, mimeType: mimeType)))
                case .toolResult(_, _, _, _, let imgData, let imgMime, _, let lp, _):
                    if let d = imgData {
                        refs.append(Ref(position: refs.count, msgIdx: mi, partIdx: pi, image: BudgetImage(data: d, linuxPath: lp, mimeType: imgMime ?? "image/jpeg")))
                    }
                default: break
                }
            }
        }
        var plan = Self.planRequestBudget(refs.map { $0.image }, maxBytes: maxBytes)
        plan.gate = gated.report
        guard plan.mutated else { return gated.report.changed ? (messages, plan) : nil }

        var resolved: [Int: String?] = [:]
        let sid = sessionId ?? "unknown"
        for ref in refs {
            let id = ref.position
            guard plan.droppedIds.contains(id) else { continue }
            if let existing = ref.image.linuxPath {
                resolved[id] = existing
            } else {
                resolved[id] = Self.ensureSpillover(ref.image.data, mimeType: ref.image.mimeType, sessionId: sid,
                                                    base: spilloverBase)
            }
        }

        var mutated = messages
        let grouped = Dictionary(grouping: refs, by: { $0.msgIdx })
        for (mi, group) in grouped {
            var newParts = mutated[mi].parts
            for ref in group {
                let id = ref.position
                guard plan.droppedIds.contains(id) else { continue }
                let path: String? = resolved[id] ?? nil
                let placeholder = Self.elidedImagePlaceholder(linuxPath: path)
                let original = newParts[ref.partIdx]
                switch original {
                case .imageData:
                    newParts[ref.partIdx] = .text(placeholder)
                case .toolResult(let id, let name, let content, let isError, _, _, let pageURL, let imgLinuxPath, let isReadback):
                    let newContent = content.isEmpty ? placeholder : "\(content)\n\(placeholder)"
                    newParts[ref.partIdx] = .toolResult(
                        id: id, name: name, content: newContent,
                        isError: isError, imageData: nil, imageMimeType: nil,
                        pageURL: pageURL, imageLinuxPath: imgLinuxPath,
                        isOffloadReadback: isReadback
                    )
                default: break
                }
            }
            mutated[mi].parts = newParts
        }
        return (mutated, plan)
    }
    // END RequestImageBudget

    // MARK: - [T-ctx-builder] The view model's inputs to RequestContextBuilder

    /// Everything RequestContextBuilder reads, taken from this view model.
    func requestContextInput() -> RequestContextBuilder.Input {
        RequestContextBuilder.Input(
            history: agentHistory,
            compaction: cachedLatestMarker,
            warmUpDrop: warmUpDropByMarker,
            helpers: effectiveHistoryHelpers(),
            sessionId: sessionId,
            spilloverBase: Self.psychePersistentBase,
            requestImageMaxBytes: Self.kRequestImageMaxBytes
        )
    }

    /// `applyRequestImageBudget(effectiveAgentHistory())` - what AgentLoop sends - through the builder,
    /// with this view model's state.
    func buildRequestContext() -> RequestContextBuilder.Output {
        let output = RequestContextBuilder.build(requestContextInput())
        if output.warmUpDrop != warmUpDropByMarker { warmUpDropByMarker = output.warmUpDrop }
        return output
    }

    /// Single-shot resize + JPEG encode at the given edge/quality.
    static func jpegEncode(_ data: Data, maxLongEdge: CGFloat, quality: CGFloat) -> Data? {
        guard let image = UIImage(data: data), let cgImage = image.cgImage else { return nil }
        let pixelW = CGFloat(cgImage.width)
        let pixelH = CGFloat(cgImage.height)
        let longest = max(pixelW, pixelH)
        let targetW: CGFloat
        let targetH: CGFloat
        if longest > maxLongEdge {
            let scale = maxLongEdge / longest
            targetW = pixelW * scale
            targetH = pixelH * scale
        } else {
            targetW = pixelW
            targetH = pixelH
        }
        let newSize = CGSize(width: targetW, height: targetH)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: newSize)) }
        return resized.jpegData(compressionQuality: quality)
    }

    /// Rewrite known provider error messages into friendlier guidance.
    static func friendlyErrorMessage(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("image content cannot exceed")
            || lower.contains("image_too_large")
            || (lower.contains("413") && lower.contains("image")) {
            return AppLocalized("Image too large for the provider. The pre-send compressor already shrank it as far as it could; try removing one or more attachments and resending.") + "\n\n" + raw
        }
        if lower.contains("timed out") || lower.contains("timeout")
            || lower.contains("request timed out") || lower.contains("secure connection")
            || lower.contains("ssl") || lower.contains("tls") {
            return raw + "\n\n" + AppLocalized("If this happened while writing a large file, the request likely died mid-generation rather than the network being down: the whole file is generated as tool arguments before the write starts. Ask for the file in smaller appended chunks, or have it generated by a short script instead.")
        }
        return raw
    }

    /// Persistent storage directory for a specific session's workspace.
    nonisolated static func psycheWorkspacePersistentDir(for sid: String) -> URL {
        psychePersistentBase.appendingPathComponent(sid, isDirectory: true)
            .appendingPathComponent("workspace", isDirectory: true)
    }

    /// Persistent storage directory for a specific session's browser snapshots.
    nonisolated static func psycheBrowserPersistentDir(for sid: String) -> URL {
        psychePersistentBase.appendingPathComponent(sid, isDirectory: true)
            .appendingPathComponent("browser", isDirectory: true)
    }

    /// Resolved base directory for App Group storage.
    nonisolated static var resolvedAppGroupContainerURL: URL {
        let fm = FileManager.default
        if let container = fm.containerURL(
            forSecurityApplicationGroupIdentifier: SharedContainerStore.appGroupID
        ) {
            return container
        }
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let fallback = base.appendingPathComponent("PsycheAppGroupFallback", isDirectory: true)
        try? fm.createDirectory(at: fallback, withIntermediateDirectories: true)
        return fallback
    }

    /// App Group container root for FileProvider-visible directories.
    nonisolated static var psycheAppGroupRoot: URL {
        resolvedAppGroupContainerURL.appendingPathComponent("PsycheFileProvider", isDirectory: true)
    }

    /// App Group subdirectory for private metadata that must not be exposed to iOS Files
    /// (mounted-folders.json, FileProvider extension logs, etc).
    nonisolated static var psycheConfigRoot: URL {
        let url = resolvedAppGroupContainerURL.appendingPathComponent("PsycheConfig", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Persistent storage directory for memory (shared across all sessions).
    nonisolated static var psycheMemoryPersistentDir: URL {
        psycheAppGroupRoot.appendingPathComponent("memory", isDirectory: true)
    }

    /// Persistent storage directory for skills (shared across all sessions).
    nonisolated static var psycheSkillsPersistentDir: URL {
        psycheAppGroupRoot.appendingPathComponent("skills", isDirectory: true)
    }

    /// Persistent storage directory for shared files (shared across all sessions).
    nonisolated static var psycheSharedPersistentDir: URL {
        psycheAppGroupRoot.appendingPathComponent("shared", isDirectory: true)
    }

    /// Persistent storage directory for MCP server configs (servers.json, daemon log).
    nonisolated static var psycheMcpServersPersistentDir: URL {
        psycheConfigRoot.appendingPathComponent("mcp-servers", isDirectory: true)
    }

    /// Resolve a `psyche://` URL to a host filesystem URL.
    nonisolated static func resolvePsycheURL(
        _ url: URL,
        sessionId: String? = nil,
        allowActiveSessionFallback: Bool = true,
        allowGlobalDirs: Bool = true,
        allowCrossSessionFallback: Bool = false,
        botId: String? = nil,
        isPrivateBot: Bool = false
    ) -> URL? {
        guard url.scheme == "psyche", let host = url.host,
              PsycheURLScope.isSafeHostSegment(host) else { return nil }
        let subPaths = PsycheURLPathDecoding.subPathCandidates(for: url)
        let fm = FileManager.default

        let scopedSessionId: String? = sessionId ?? (allowActiveSessionFallback ? activeSessionId : nil)

        let binding: BotFsBinding? = {
            if let botId, BotDirectoryLayout.isValidBotId(botId) {
                return BotFsBinding(botId: botId, isPrivate: isPrivateBot)
            }
            if let sid = scopedSessionId {
                return PsycheFsRouter.shared.botBinding(for: sid)
            }
            return nil
        }()
        if let binding {
            let botRoot = BotDirectoryLayout.botRoot(for: binding.botId)
            if host == "workspace" || host == "memory" || host == "browser" {
                if let found = PsycheURLScope.firstExisting(host: host, subPaths: subPaths, under: botRoot) {
                    return found
                }
                if binding.isPrivate && host == "memory" { return nil }
            }
            if binding.isPrivate && host == "shared" {
                let privateRoot = BotDirectoryLayout.privateSharedDir(for: binding.botId)
                for subPath in subPaths {
                    let candidate = privateRoot.appendingPathComponent(subPath)
                    if let found = PsycheURLScope.resolvedExisting(candidate,
                                                                   under: privateRoot,
                                                                   fileManager: fm) {
                        return found
                    }
                }
                return nil
            }
        }
        if let sid = scopedSessionId, PsycheURLScope.isSafeHostSegment(sid) {
            let sessionRoot = psychePersistentBase.appendingPathComponent(sid, isDirectory: true)
            if let found = PsycheURLScope.firstExisting(host: host, subPaths: subPaths, under: sessionRoot) {
                return found
            }
        }

        if allowGlobalDirs, PsycheURLScope.globalHosts.contains(host) {
            let globalDirs: [(String, URL)] = [
                ("skills", psycheSkillsPersistentDir),
                ("memory", psycheMemoryPersistentDir),
                ("shared", psycheSharedPersistentDir),
            ]
            for (subdir, dir) in globalDirs where host == subdir {
                for subPath in subPaths {
                    let candidate = dir.appendingPathComponent(subPath)
                    if let found = PsycheURLScope.resolvedExisting(candidate, under: dir, fileManager: fm) {
                        return found
                    }
                }
            }
        }

        if allowCrossSessionFallback,
           let sessions = try? fm.contentsOfDirectory(atPath: psychePersistentBase.path) {
            for sid in sessions where PsycheURLScope.isSafeHostSegment(sid) {
                let sessionRoot = psychePersistentBase.appendingPathComponent(sid, isDirectory: true)
                if let found = PsycheURLScope.firstExisting(host: host, subPaths: subPaths, under: sessionRoot) {
                    return found
                }
            }
        }
        return nil
    }

    struct OffloadResult {
        let linuxPath: String
    }

    /// Save large tool output to persistent storage.
    func offloadToolOutput(_ output: String, toolName: String, toolId: String) -> OffloadResult {
        let fm = FileManager.default
        let sid = sessionId ?? "unknown"

        let persistDir = Self.psycheOffloadsPersistentDir(for: sid)
        try? fm.createDirectory(at: persistDir, withIntermediateDirectories: true)

        let timestamp = Int(Date().timeIntervalSince1970)
        let sanitizedName = toolName.replacingOccurrences(of: "/", with: "_")
        let fileName = "\(sanitizedName)_\(timestamp)_\(toolId.prefix(8)).txt"
        let persistPath = persistDir.appendingPathComponent(fileName)
        try? output.write(to: persistPath, atomically: true, encoding: .utf8)

        let linuxPath = "\(Self.psycheOffloadsLinuxDir)/\(fileName)"
        return OffloadResult(linuxPath: linuxPath)
    }

}

// MARK: - [T-ctx-builder] Request context: history -> what the provider is sent

/// The single entry for building a model request's message list.
@MainActor
enum RequestContextBuilder {
    struct Input {
        /// The view model's `agentHistory`.
        var history: [AgentMessage]
        /// The latest compaction marker (`cachedLatestMarker`), nil if none.
        var compaction: CompactMarker?
        /// The warm-up trim cache (`warmUpDropByMarker`); updated in `Output`.
        var warmUpDrop: [String: Int]
        /// walk-back / n-th user text / warm-up trim, bound to the history.
        var helpers: AIChatViewModel.EffectiveHistoryHelpers
        /// Session id for spillover file names ("unknown" when nil).
        var sessionId: String?
        /// Root that spillover copies of elided images are written under
        /// (`<root>/<sid>/attachments/spillover/`); production: psychePersistentBase.
        var spilloverBase: URL
        /// Request image budget in base64 wire bytes; production: 25 MB.
        var requestImageMaxBytes: Int
    }

    struct Output {
        /// The message list handed to the provider (`streamMessage(messages:)`).
        let messages: [AgentMessage]
        /// Stage 1 result, before the image budget.
        let effectiveHistory: [AgentMessage]
        /// The image-stage plan, nil when the images went out unchanged (no gate change, nothing elided).
        let budgetPlan: AIChatViewModel.RequestBudgetPlan?
        /// The warm-up trim cache after this build.
        let warmUpDrop: [String: Int]
    }

    /// Stage 1 - what effectiveAgentHistory() returns.
    static func effectiveHistory(_ input: Input, warmUpDrop: inout [String: Int]) -> [AgentMessage] {
        let sliced = AIChatViewModel.effectiveHistory(input.history, marker: input.compaction,
                                                      warmUpDrop: &warmUpDrop, helpers: input.helpers)
        return AIChatViewModel.effectiveHistoryFilters(sliced, agentHistoryCount: input.history.count,
                                                       markerId: input.compaction?.id)
    }

    /// Stage 2 - applyRequestImageBudget(_:) with the Input's spillover root and budget.
    static func budgeted(_ messages: [AgentMessage], _ input: Input) -> (messages: [AgentMessage], plan: AIChatViewModel.RequestBudgetPlan?) {
        guard let budgeted = AIChatViewModel.budgetedRequestImages(messages, sessionId: input.sessionId,
                                                                   spilloverBase: input.spilloverBase,
                                                                   maxBytes: input.requestImageMaxBytes) else { return (messages, nil) }
        let plan = budgeted.plan
        let mutated = budgeted.messages
        guard plan.mutated else { return (mutated, plan) }

        logger.info("[ImageBudget] request-level (silent): dropped=\(plan.droppedCount)/\(plan.totalCount) keptBytes=\(plan.keptBytes) elidedBytes=\(plan.elidedBytes) (base64 wire bytes, budget=\(AIChatViewModel.kRequestImageMaxBytes))")

        return (mutated, plan)
    }

    /// Stage 1 then stage 2.
    static func build(_ input: Input) -> Output {
        var drop = input.warmUpDrop
        let history = effectiveHistory(input, warmUpDrop: &drop)
        let (messages, plan) = budgeted(history, input)
        return Output(messages: messages, effectiveHistory: history, budgetPlan: plan, warmUpDrop: drop)
    }
}

// MARK: - [T-image-gate] One image rule for every model request

// BEGIN ModelImageGate
/// The one rule every image follows before a model sees it: JPEG or PNG only, long edge <= 2000 px,
/// within the per-image byte cap, pixels upright, MIME taken from the bytes.
enum ModelImageGate {
    /// Bump when the output for a given input changes (cache key).
    static let version = 1
    static let maxLongEdge = 2000
    static let jpegQuality: CGFloat = 0.85

    /// Image container, from the magic bytes.
    enum Format: String {
        case jpeg, png, gif, webp, heic, bmp, tiff, unknown
    }

    struct Result {
        enum Kind: String { case original, converted, failed }
        let kind: Kind
        /// Bytes for the model; nil when `kind == .failed`.
        let data: Data?
        /// "image/jpeg" or "image/png"; nil when failed.
        let mimeType: String?
        /// Why the image was converted or could not be sent; "" for original.
        let reason: String
        let width: Int
        let height: Int
    }

    struct Stats: Equatable {
        var hits = 0, misses = 0, original = 0, converted = 0, failed = 0
    }

    // MARK: - Entry point

    /// The model-ready form of `data`. `maxBytes` is the raw byte cap for one image (callers pass the raw
    /// equivalent of kPerImageMaxBytes).
    static func prepare(_ data: Data, maxBytes: Int) -> Result {
        let key = "v\(version)|\(maxBytes)|\(sha256Hex(data))" as NSString
        if let hit = cache.object(forKey: key) {
            count { $0.hits += 1 }
            return hit.result(input: data)
        }
        let result = compute(data, maxBytes: maxBytes)
        cache.setObject(ResultBox(result), forKey: key, cost: result.kind == .converted ? result.data?.count ?? 0 : 0)
        count {
            $0.misses += 1
            switch result.kind {
            case .original: $0.original += 1
            case .converted: $0.converted += 1
            case .failed: $0.failed += 1
            }
        }
        return result
    }

    /// Text sent instead of an image the gate could not turn into a valid one, so the model knows an image
    /// was there and where to find it.
    static func failurePlaceholder(reason: String, linuxPath: String?) -> String {
        if let p = linuxPath {
            return "[image not sent: \(reason). Original at \(p) — re-fetch with `read_image \(p)` if you need to see it.]"
        }
        return "[image not sent: \(reason).]"
    }

    static func sniffFormat(_ data: Data) -> Format {
        let b = [UInt8](data.prefix(12))
        guard b.count >= 4 else { return .unknown }
        if b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return .jpeg }
        if b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 { return .png }
        if b[0] == 0x47, b[1] == 0x49, b[2] == 0x46, b[3] == 0x38 { return .gif }
        if b[0] == 0x42, b[1] == 0x4D { return .bmp }
        if (b[0] == 0x49 && b[1] == 0x49 && b[2] == 0x2A && b[3] == 0x00)
            || (b[0] == 0x4D && b[1] == 0x4D && b[2] == 0x00 && b[3] == 0x2A) { return .tiff }
        if b.count >= 12 {
            let tag4 = String(bytes: b[8..<12], encoding: .ascii) ?? ""
            if b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46, tag4 == "WEBP" { return .webp }
            let box = String(bytes: b[4..<8], encoding: .ascii) ?? ""
            if box == "ftyp", ["heic", "heix", "hevc", "hevx", "mif1", "msf1", "heim", "heis"].contains(tag4) { return .heic }
        }
        return .unknown
    }

    // MARK: - Stats (tests and diagnostics)

    static var stats: Stats {
        lock.lock(); defer { lock.unlock() }
        return _stats
    }

    /// Clears the cache and the counters (tests only).
    static func resetForTesting() {
        cache.removeAllObjects()
        lock.lock(); _stats = Stats(); lock.unlock()
    }

    // MARK: - Implementation

    /// A cached verdict.
    private final class ResultBox: NSObject {
        let stored: Result
        init(_ r: Result) {
            stored = r.kind == .original
                ? Result(kind: .original, data: nil, mimeType: r.mimeType, reason: r.reason, width: r.width, height: r.height)
                : r
        }
        func result(input: Data) -> Result {
            stored.kind == .original
                ? Result(kind: .original, data: input, mimeType: stored.mimeType, reason: "", width: stored.width, height: stored.height)
                : stored
        }
    }

    private static let cache: NSCache<NSString, ResultBox> = {
        let c = NSCache<NSString, ResultBox>()
        c.countLimit = 1024
        c.totalCostLimit = 64 * 1024 * 1024
        return c
    }()
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _stats = Stats()

    private static func count(_ f: (inout Stats) -> Void) {
        lock.lock(); f(&_stats); lock.unlock()
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func failed(_ reason: String, _ w: Int = 0, _ h: Int = 0) -> Result {
        Result(kind: .failed, data: nil, mimeType: nil, reason: reason, width: w, height: h)
    }

    private static func compute(_ data: Data, maxBytes: Int) -> Result {
        guard !data.isEmpty else { return failed("the image file is empty (0 bytes)") }
        let format = sniffFormat(data)
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              CGImageSourceGetCount(src) > 0 else {
            return failed("the bytes are not a readable image")
        }
        let index = format == .gif ? 0 : CGImageSourceGetPrimaryImageIndex(src)
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, index, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else {
            return failed("the image has no readable size")
        }
        guard CGImageSourceGetStatusAtIndex(src, index) == .statusComplete else {
            return failed("the image data is truncated or corrupt", w, h)
        }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let hasAlpha = props[kCGImagePropertyHasAlpha] as? Bool ?? false

        var reasons: [String] = []
        if format != .jpeg && format != .png { reasons.append("format \(format.rawValue)") }
        if max(w, h) > maxLongEdge { reasons.append("\(w)x\(h) over \(maxLongEdge) px") }
        if data.count > maxBytes { reasons.append("\(data.count) bytes over \(maxBytes)") }
        if orientation != 1 { reasons.append("EXIF orientation \(orientation)") }
        if (format == .jpeg || format == .png) && !hasEndMarker(data, format) { reasons.append("no \(format.rawValue) end marker") }
        if reasons.isEmpty {
            return Result(kind: .original, data: data, mimeType: format == .png ? "image/png" : "image/jpeg",
                          reason: "", width: w, height: h)
        }

        let keepAlpha = hasAlpha && format != .jpeg
        let full = min(maxLongEdge, max(w, h))
        let ladder: [(edge: Int, quality: CGFloat)] = [
            (full, jpegQuality), (min(full, 1600), 0.8), (min(full, 1280), 0.75),
            (min(full, 1024), 0.7), (min(full, 800), 0.6), (min(full, 640), 0.5),
        ]
        var thumbs: [Int: CGImage] = [:]
        for step in ladder {
            guard let thumb = thumbs[step.edge]
                    ?? decode(src, index: index, format: format, width: w, height: h, orientation: orientation, maxPixelSize: step.edge) else {
                return failed("the image could not be decoded", w, h)
            }
            thumbs[step.edge] = thumb
            if keepAlpha, step.quality == jpegQuality, let png = encode(thumb, type: "public.png", quality: nil),
               png.count <= maxBytes {
                return Result(kind: .converted, data: png, mimeType: "image/png", reason: reasons.joined(separator: ", "),
                              width: thumb.width, height: thumb.height)
            }
            let opaque = keepAlpha || thumb.alphaInfo.hasAlpha ? flattenedOnWhite(thumb) ?? thumb : thumb
            if let jpeg = encode(opaque, type: "public.jpeg", quality: step.quality), jpeg.count <= maxBytes {
                return Result(kind: .converted, data: jpeg, mimeType: "image/jpeg", reason: reasons.joined(separator: ", "),
                              width: thumb.width, height: thumb.height)
            }
        }
        return failed("the image could not be compressed under \(maxBytes) bytes", w, h)
    }

    /// Sampled decode to at most `maxPixelSize` on the long edge, upright.
    private static func decode(_ src: CGImageSource, index: Int, format: Format, width w: Int, height h: Int,
                               orientation: Int, maxPixelSize edge: Int) -> CGImage? {
        if orientation == 1, format == .png || format == .tiff {
            var factor = 1
            while factor < 8, Double(max(w, h)) / Double(factor * 2) >= 0.9 * Double(edge) { factor *= 2 }
            if factor > 1, let sub = CGImageSourceCreateImageAtIndex(
                src, index, [kCGImageSourceSubsampleFactor: factor, kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
                return max(sub.width, sub.height) <= edge ? sub : scaled(sub, toLongEdge: edge)
            }
        }
        return thumbnail(src, index: index, maxPixelSize: edge)
    }

    private static func scaled(_ image: CGImage, toLongEdge edge: Int) -> CGImage? {
        let scale = Double(edge) / Double(max(image.width, image.height))
        let w = max(1, Int((Double(image.width) * scale).rounded())), h = max(1, Int((Double(image.height) * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// JPEG: an EOI marker (FF D9) in the last 4 KB (trailers after it are legal); PNG: the IEND chunk in
    /// the last 12 bytes.
    private static func hasEndMarker(_ data: Data, _ format: Format) -> Bool {
        switch format {
        case .jpeg:
            let tail = [UInt8](data.suffix(4096))
            return zip(tail, tail.dropFirst()).contains { $0 == 0xFF && $1 == 0xD9 }
        case .png:
            return data.suffix(12).range(of: Data("IEND".utf8)) != nil
        default:
            return true
        }
    }

    /// ImageIO's thumbnail path: decodes straight to at most `maxPixelSize` on the long edge, applying the
    /// EXIF orientation.
    private static func thumbnail(_ src: CGImageSource, index: Int, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, index, options as CFDictionary)
    }

    /// `type`: a UTI ("public.jpeg" / "public.png").
    private static func encode(_ image: CGImage, type: String, quality: CGFloat?) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type as CFString, 1, nil) else { return nil }
        var props: [CFString: Any] = [:]
        if let quality { props[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    /// JPEG has no alpha: composite transparent pixels onto white (what a viewer shows) instead of letting
    /// the encoder turn them black.
    private static func flattenedOnWhite(_ image: CGImage) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        return ctx.makeImage()
    }
}

private extension CGImageAlphaInfo {
    var hasAlpha: Bool {
        switch self {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: return true
        }
    }
}
// END ModelImageGate
