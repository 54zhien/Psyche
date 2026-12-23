import Foundation
import os.log

private let logger = AppLogger(category: "SessionFork")

/// Handles forking remote sessions (deep copy) and copying remote skills/memories to local device.
@MainActor
final class SessionForkManager {
    static let shared = SessionForkManager()
    private init() {}

    // MARK: - Fork Remote Session

    /// Fork a remote session into a new local session with deep-copied messages.
    func forkSession(remoteSessionId: String, remoteDeviceId: String) async -> ChatSession? {
        let store = ChatStore.shared

        // Load remote session
        let remoteSessions = await store.listRemoteSessions(deviceId: remoteDeviceId)
        guard let remoteSession = remoteSessions.first(where: { $0.id == remoteSessionId }) else {
            logger.error("[Fork] Remote session not found: \(remoteSessionId)")
            return nil
        }

        // Create new local session
        let forkTitle = (remoteSession.title ?? "Untitled") + " (Fork)"
        let targetBotId = remoteSession.botId ?? BotProfile.defaultMainId
        let newSession = await store.createSession(
            modelId: remoteSession.modelId,
            title: forkTitle,
            source: "copy",
            botId: targetBotId
        )

        // Update category if present
        if let category = remoteSession.category {
            await store.updateSessionTitle(newSession.id, title: forkTitle, category: category)
        }

        // Load and deep-copy messages
        let remoteMessages = await store.loadRemoteMessages(sessionId: remoteSessionId, deviceId: remoteDeviceId)
        for msg in remoteMessages {
            let newMsg = RawMessage(
                id: UUID().uuidString,
                sessionId: newSession.id,
                role: msg.role,
                parts: msg.parts,
                createdAt: msg.createdAt,
                tokenUsage: msg.tokenUsage,
                reasoningContent: msg.reasoningContent,
                streamInterruptCount: msg.streamInterruptCount
            )
            await store.appendMessage(newMsg)
        }

        logger.info("[Fork] Forked remote session \(remoteSessionId) → \(newSession.id) (\(remoteMessages.count) messages)")
        NotificationCenter.default.post(name: .sessionDidCreate, object: newSession.id)

        return newSession
    }

    // MARK: - Copy Remote Skill

    /// Copy a remote skill to the local device.
    func copyRemoteSkill(skillId: String, deviceId: String) async -> Bool {
        let remoteSkills = await ChatStore.shared.listRemoteSkills(deviceId: deviceId)
        guard let skill = remoteSkills.first(where: { $0.id == skillId }) else {
            logger.error("[Fork] Remote skill not found: \(skillId)")
            return false
        }

        // Build SKILL.md content from body
        let content = skill.body.isEmpty ? "---\nname: \(skill.name)\ndescription: \(skill.description)\nversion: \(skill.version)\n---\n" : skill.body

        do {
            try SkillStore.shared.importSkill(content: content, source: .file)
            logger.info("[Fork] Copied remote skill: \(skill.name)")
            return true
        } catch {
            logger.error("[Fork] Failed to copy skill: \(error)")
            return false
        }
    }

    // MARK: - Copy Remote Memory

    /// Copy a remote memory file to the local memory directory.
    func copyRemoteMemory(memoryId: String, deviceId: String) async -> Bool {
        let remoteMemories = await ChatStore.shared.listRemoteMemories(deviceId: deviceId)
        guard let memory = remoteMemories.first(where: { $0.id == memoryId }) else {
            logger.error("[Fork] Remote memory not found: \(memoryId)")
            return false
        }

        let memoryDir = AIChatViewModel.psycheMemoryPersistentDir
        try? FileManager.default.createDirectory(at: memoryDir, withIntermediateDirectories: true)

        let destURL = memoryDir.appendingPathComponent(memory.fileName)
        do {
            try memory.content.write(to: destURL, atomically: true, encoding: String.Encoding.utf8)
            logger.info("[Fork] Copied remote memory: \(memory.fileName)")
            return true
        } catch {
            logger.error("[Fork] Failed to copy memory: \(error)")
            return false
        }
    }
}
