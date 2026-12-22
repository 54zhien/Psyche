import Foundation
import UIKit

private let logger = AppLogger(category: "AIChatVM")

// MARK: - Kernel Boot + Prompt Queue + Psyche paths + Dynamic Max Tokens

extension AIChatViewModel {

    // MARK: - Kernel Boot

    func ensureKernelBooted() {
        guard kernelStatus == .notBooted else { return }
        kernelStatus = .booting

        Task {
            let bootStart = CFAbsoluteTimeGetCurrent()
            do {
                if !ISHKernel.shared.isBooted {
                    let installStart = CFAbsoluteTimeGetCurrent()
                    try RootfsManager.shared.installIfNeeded()
                    let installElapsed = (CFAbsoluteTimeGetCurrent() - installStart) * 1000
                    logger.info("[KernelBoot] installIfNeeded: \(String(format: "%.1f", installElapsed))ms")

                    let kernelStart = CFAbsoluteTimeGetCurrent()
                    let rootPath = RootfsManager.shared.rootfsPath.path
                    let err = ISHKernel.shared.boot(withRootPath: rootPath)
                    let kernelElapsed = (CFAbsoluteTimeGetCurrent() - kernelStart) * 1000
                    logger.info("[KernelBoot] kernel boot call: \(String(format: "%.1f", kernelElapsed))ms")
                    if err < 0 {
                        kernelStatus = .failed("Kernel boot failed: \(err)")
                        return
                    }
                    installSessionFileChangeTracker(kernel: ISHKernel.shared)

                    PsycheFsRouter.shared.installHook()
                }
                RootfsManager.shared.applyDefaultMountOverlay()
                Task { @MainActor in MirrorSpeedTestViewModel.shared.autoDetectOnceIfNeeded() }
                kernelStatus = .booted
                let totalElapsed = (CFAbsoluteTimeGetCurrent() - bootStart) * 1000
                logger.info("[KernelBoot] TOTAL: \(String(format: "%.1f", totalElapsed))ms")
            } catch {
                kernelStatus = .failed(error.localizedDescription)
                logger.error("[KernelBoot] error: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Prompt Queue

    /// Queue the current input text as a prompt to be injected into the running agent loop.
    func enqueuePrompt(silent: Bool = false, deferUntilIdle: Bool = false,
                       overrideText: String? = nil) {
        let usingComposer = overrideText == nil
        let text = (overrideText ?? inputText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty, isProcessing else { return }
        if !silent {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        if !silent && !deferUntilIdle {
            supersedePendingUserAsk()
        }
        let pendingAttachments = attachments
        let pastePlanned = planPastedCards(for: text)
        var prompt = QueuedPrompt(text: text, attachments: pendingAttachments,
                                  pastePlan: pastePlanned.plan)
        prompt.deferUntilIdle = deferUntilIdle
        promptQueue.append(prompt)
        let chatMsg = ChatMessage(role: .user, content: text, isQueued: true)
        chatMsg.queuedPromptId = prompt.id
        chatMsg.inputAttachments = pendingAttachments
        chatMsg.attachments = pastePlanned.metas
        messages.append(chatMsg)
        scrollToBottomSignal.send()
        if usingComposer { inputText = "" }
        attachments = []
        logger.info("Enqueued prompt (\(text.count)ch, \(pendingAttachments.count) attachments), queue size=\(self.promptQueue.count)")
        logger.info("📋[QueueDiag] ENQUEUE candidate id=\(prompt.id.uuidString.prefix(8)) text(prefix100)=\"\(text.prefix(100))\"")
        dumpQueueSnapshot("after-enqueue")
    }

    /// Remove a queued prompt by ID and its corresponding chat message.
    func removeQueuedPrompt(id: UUID) {
        promptQueue.removeAll { $0.id == id }
        messages.removeAll { $0.queuedPromptId == id }
    }

    /// Withdraw a queued message from the chat before it gets injected into the agent loop.
    func withdrawQueuedMessage(_ messageId: UUID) {
        guard let msg = messages.first(where: { $0.id == messageId }), msg.isQueued,
              let promptId = msg.queuedPromptId else { return }
        promptQueue.removeAll { $0.id == promptId }
        messages.removeAll { $0.id == messageId }
        logger.info("Withdrew queued message, queue size=\(self.promptQueue.count)")
    }

    // MARK: - /var/psyche/ Shared Directory

    nonisolated static let psycheLinuxBaseDir = "/var/psyche"
    nonisolated static let psycheAttachmentsLinuxDir = "/var/psyche/attachments"
    nonisolated static let psycheOffloadsLinuxDir = "/var/psyche/offloads"
    nonisolated static let psycheWorkspaceLinuxDir = "/var/psyche/workspace"
    nonisolated static let psycheBrowserLinuxDir = "/var/psyche/browser"
    nonisolated static let psycheMemoryLinuxDir = "/var/psyche/memory"
    nonisolated static let psycheSkillsLinuxDir = "/var/psyche/skills"
    nonisolated static let psycheSharedLinuxDir = "/var/psyche/shared"
    nonisolated static let psycheMcpServersLinuxDir = "/var/psyche/mcp-servers"
    nonisolated static let psycheMountsLinuxDir = "/var/psyche/mounts"

    /// iOS persistent base for all psyche data (Library/PsycheChat/psyche/).
    nonisolated static var psychePersistentBase: URL {
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        return lib.appendingPathComponent("PsycheChat/psyche", isDirectory: true)
    }

    /// Persistent storage directory for a specific session's offloads.
    nonisolated static func psycheOffloadsPersistentDir(for sid: String) -> URL {
        psychePersistentBase.appendingPathComponent(sid, isDirectory: true)
            .appendingPathComponent("offloads", isDirectory: true)
    }

    /// Persistent storage directory for a specific session's attachments.
    nonisolated static func psycheAttachmentsPersistentDir(for sid: String) -> URL {
        psychePersistentBase.appendingPathComponent(sid, isDirectory: true)
            .appendingPathComponent("attachments", isDirectory: true)
    }

    /// Persistent storage directory for a specific session's uploaded attachments.
    static func psycheUploadsDir(for sid: String) -> URL {
        psycheAttachmentsPersistentDir(for: sid)
            .appendingPathComponent("uploads", isDirectory: true)
    }

    /// Downsample a freshly-captured `UIImage` (e.g. from the built-in camera) and encode it as JPEG.
    static func downsampledCameraJPEG(_ image: UIImage,
                                      maxLongEdge: CGFloat = 2560,
                                      quality: CGFloat = 0.82) -> Data? {
        guard image.cgImage != nil else {
            return image.jpegData(compressionQuality: quality)
        }
        let pixelW = image.size.width * image.scale
        let pixelH = image.size.height * image.scale
        let longest = max(pixelW, pixelH)
        guard longest > maxLongEdge else {
            return image.jpegData(compressionQuality: quality)
        }
        let scale = maxLongEdge / longest
        let newSize = CGSize(width: (pixelW * scale).rounded(), height: (pixelH * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: newSize)) }
        return resized.jpegData(compressionQuality: quality)
    }

    /// Resize image so its longest edge is at most `maxLongEdge` pixels.
    static func resizedImageData(_ data: Data, maxLongEdge: CGFloat = 2000) -> Data? {
        guard let image = UIImage(data: data), image.cgImage != nil else { return nil }
        let pixelW = image.size.width * image.scale
        let pixelH = image.size.height * image.scale
        let longest = max(pixelW, pixelH)
        guard longest > maxLongEdge else { return nil }
        let scale = maxLongEdge / longest
        let newSize = CGSize(width: pixelW * scale, height: pixelH * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: newSize)) }
        return resized.jpegData(compressionQuality: 0.85)
    }

    /// Encode an image into a JPEG that fits under `targetMaxBytes`, falling back through progressively
    /// smaller max-edges and lower JPEG qualities.
    static func compressedImageDataUnderBudget(
        _ data: Data,
        targetMaxBytes: Int
    ) -> (data: Data, didCompress: Bool) {
        guard data.count > targetMaxBytes else { return (data, false) }
        let passes: [(maxEdge: CGFloat, quality: CGFloat)] = [
            (2000, 0.80),
            (1600, 0.75),
            (1280, 0.70),
            (1024, 0.65),
            (800,  0.55),
            (640,  0.45),
        ]
        var best: Data = data
        for (edge, q) in passes {
            guard let encoded = jpegEncode(data, maxLongEdge: edge, quality: q) else { continue }
            if encoded.count < best.count { best = encoded }
            if encoded.count <= targetMaxBytes { return (encoded, true) }
        }
        return (best, true)
    }

    // MARK: - Dynamic Max Tokens

    /// Effective context window for the given model, respecting the bound group's context-limit override.
    func effectiveContextWindow(for model: LLMModel) -> Int {
        resolvedContextWindow(for: model).window
    }

    /// The window plus whether it came from a user-chosen group cap, which `ContextPolicy` needs in order
    /// to pick proportional thresholds ().
    func resolvedContextWindow(for model: LLMModel) -> (window: Int, isUserCap: Bool) {
        let native = model.contextWindowTokens
        guard let override = activeGroupContextLimit(), override > 0, override < Int.max else {
            return (native, false)
        }
        guard native > 0 else { return (override, true) }
        return override < native ? (override, true) : (native, false)
    }

    /// The bound group's context-limit override for the current session, or nil when the session is bound
    /// to a direct entry / has no binding / the group has no limit configured.
    private func activeGroupContextLimit() -> Int? {
        guard let sid = sessionId,
              let binding = ProviderConfigStore.shared.binding(for: sid),
              case .group(let gid, _) = binding.primarySource,
              let group = ProviderConfigStore.shared.group(for: gid) else { return nil }
        return group.contextLimitTokens
    }

    /// Hard ceiling on max_tokens the implementation ever send to a provider, regardless of what the model
    /// itself claims.
    static let globalMaxTokensCeiling: Int = 128_000

    /// Compute max output tokens that fits within the remaining context window.
    func dynamicMaxTokens(provider: any AgentProvider, model: LLMModel, lastContextTokens: Int = 0) -> Int {
        let modelOrProvider = model.maxOutputTokens ?? provider.defaultMaxTokens
        let upperBound = min(Self.globalMaxTokensCeiling, modelOrProvider)

        let contextWindow = effectiveContextWindow(for: model)
        guard contextWindow > 0 else { return upperBound }

        let inputTokens = lastContextTokens > 0 ? lastContextTokens : estimateContextTokens()
        let remaining = contextWindow - inputTokens

        if remaining <= 0 {
            logger.warning("⚠️ dynamicMaxTokens: input \(inputTokens) tokens EXCEEDS context window \(contextWindow) (over by \(inputTokens - contextWindow)) — request would overflow; compaction guard should have fired")
        }

        let floor = min(1024, upperBound)
        let clamped = max(remaining, floor)
        let result = min(upperBound, clamped)

        if result != upperBound {
            logger.info("📐 dynamicMaxTokens: \(result) (upperBound \(upperBound), remaining \(remaining), floor \(floor), window \(contextWindow), input \(inputTokens))")
        }
        logger.info("📐 maxTokens=\(result) src=\(model.maxOutputTokens != nil ? "model(\(model.maxOutputTokens!))" : "providerDefault(\(provider.defaultMaxTokens))") ceiling=\(Self.globalMaxTokensCeiling) model=\(model.id)")
        return result
    }

}
