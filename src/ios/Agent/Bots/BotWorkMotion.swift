import Combine
import Foundation

extension BotWorkMotion {
    static func isSpeaking(reading: Bool, paused: Bool, message: UUID?, phase: ReplyPlayback.Phase) -> Bool {
        // clear() clears the message, but can leave the last playback phase behind.
        if message != nil { return phase == .playing }
        return reading && !paused
    }

    static func home(for bot: BotProfile) -> BotWorkMotion {
        guard let id = bot.activeSessionId else { return .resting }
        return ViewModelCache.shared.portraitMotion(for: id) ?? .resting
    }
}

extension BotRoomOrchestrator {
    func portraitMotion(botID: String, roomID: String?) -> BloubActivity? {
        let id = roomID ?? activeSpeakerByRoom.first(where: { $0.value == botID })?.key
        guard let id, activeSpeakerByRoom[id] == botID else { return nil }
        return speakerPhaseByRoom[id] ?? .thinking
    }
}

extension AIChatViewModel {
    /// Observe the current block rather than sampling whichever text bubble is
    /// currently on screen. A queued user line does not replace a running turn.
    func makePortraitMotion() -> BotWorkMotion {
        let work = BotWorkMotion()
        let blocks = $messages
            .map { messages -> ChatMessage? in
                let tail = messages.last { !$0.isQueued && !$0.awaitingHistoryEntry && !$0.isInternalBridge }
                return tail?.role == .assistant ? tail : nil
            }
            .removeDuplicates(by: { $0 === $1 })
            .map { message -> AnyPublisher<BloubActivity, Never> in
                guard let message else { return Just(BloubActivity.thinking).eraseToAnyPublisher() }
                return message.$blocks
                    .map { $0.last }
                    .removeDuplicates(by: { $0 === $1 })
                    .map { block -> AnyPublisher<BloubActivity, Never> in
                        guard let block else { return Just(BloubActivity.thinking).eraseToAnyPublisher() }
                        return block.$kind.combineLatest(block.$toolStatus, block.$content.map(\.isEmpty).removeDuplicates())
                            .map { kind, status, empty in
                                Self.portraitPhase(kind: kind, status: status, empty: empty)
                            }
                            .removeDuplicates()
                            .eraseToAnyPublisher()
                    }
                    .switchToLatest()
                    .eraseToAnyPublisher()
            }
            .switchToLatest()
            .removeDuplicates()

        let state = $isProcessing.combineLatest($isCompacting, $isLoadingSession, $canResume)
        let reading = $isReadingAloud.combineLatest($speechPaused, replyPlayback.$messageID, replyPlayback.$phase)
            .map { reading, paused, message, phase in
                BotWorkMotion.isSpeaking(reading: reading, paused: paused, message: message, phase: phase)
            }
            .removeDuplicates()
        let errors = $errorMessage.map { $0 != nil }.removeDuplicates()
        var wasRunning = false
        var wasReading = false
        work.observation = state.combineLatest(blocks, reading, errors)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak work] state, block, speaking, failed in
                guard let self, let work else { return }
                let (running, compacting, loading, interrupted) = state
                defer { wasRunning = running; wasReading = speaking }
                let next: BloubActivity
                if loading { next = .egg }
                else if speaking { next = .play }
                else if compacting { next = .swirl }
                else if running { next = block }
                else if failed || self.messages.last?.error != nil { next = .alert }
                else if interrupted { next = .exclaim }
                else if wasReading { next = .wink }
                else if wasRunning && self.messages.last?.role == .assistant && !self.userDidCancel {
                    next = .burst
                } else { next = .idle }

                guard next != work.phase else { return }
                if next == .idle && work.finish != nil { return }
                work.finish?.cancel()
                work.finish = nil
                work.phase = next
                if next == .wink || next == .burst {
                    work.finish = Task { @MainActor [weak work] in
                        try? await Task.sleep(nanoseconds: UInt64(next.duration * 1_000_000_000))
                        guard !Task.isCancelled, let work, work.phase == next else { return }
                        work.finish = nil
                        work.phase = .idle
                    }
                }
            }
        return work
    }

    static func portraitPhase(kind: AssistantBlockKind, status: ToolBlockStatus?, empty: Bool) -> BloubActivity {
        if kind == .text { return empty ? .thinking : .play }
        if kind == .thinking || kind == .info { return .thinking }
        switch status {
        case .success, .cancelled: return .thinking
        case .failed: return .alert
        default: break
        }
        switch kind {
        case .delegateTool: return .comet
        case .userAskTool: return .notify
        case .fileReadTool, .fileEditTool, .fileWriteTool: return .hexagon
        case .readImageTool: return .wide
        case .memoryTool: return .swirl
        default: return .orbit
        }
    }
}
