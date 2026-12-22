import Foundation

/// Mirror types used as the "syncable shape" of local models.

// MARK: - SyncedSession

struct SyncedSession: Syncable {
    var id: String
    var title: String?
    var category: String?
    var modelId: String
    var createdAt: Date
    var updatedAt: Date
    var memoryEnabled: Int
    var modelBinding: String?
    var pinnedAt: Date?
    var folderId: String?
    var parentSessionId: String?
    var parentToolUseId: String?

    static let syncMetadata: SyncTypeMetadata<SyncedSession> = {
        typealias F = FieldDescriptor<SyncedSession>
        return SyncTypeMetadata<SyncedSession>(
            recordType: "SessionV2",
            idKeyPath: \SyncedSession.id,
            scope: .perObject(\SyncedSession.id),
            fields: [
                F.string("sessionId",        \SyncedSession.id),
                F.optionalString("title",    \SyncedSession.title),
                F.optionalString("category", \SyncedSession.category),
                F.string("modelId",          \SyncedSession.modelId),
                F.date("createdAt",          \SyncedSession.createdAt),
                F.date("updatedAt",          \SyncedSession.updatedAt),
                F.int("memoryEnabled",       \SyncedSession.memoryEnabled),
                F.optionalString("modelBinding", \SyncedSession.modelBinding),
                F.optionalDate("pinnedAt",   \SyncedSession.pinnedAt),
                F.optionalString("folderId", \SyncedSession.folderId),
                F.optionalString("parentSessionId", \SyncedSession.parentSessionId),
                F.optionalString("parentToolUseId", \SyncedSession.parentToolUseId),
            ],
            conflictPolicy: .lastWriteWinsByField(\SyncedSession.updatedAt),
            version: 1
        )
    }()

    static func from(_ s: ChatSession, memoryEnabled: Bool, modelBinding: String?) -> SyncedSession {
        SyncedSession(
            id: s.id,
            title: s.title,
            category: s.category,
            modelId: s.modelId,
            createdAt: s.createdAt,
            updatedAt: s.updatedAt,
            memoryEnabled: memoryEnabled ? 1 : 0,
            modelBinding: modelBinding,
            pinnedAt: s.pinnedAt,
            folderId: s.folderId,
            parentSessionId: s.parentSessionId,
            parentToolUseId: s.parentToolUseId
        )
    }
}

// MARK: - SyncedMessage

struct SyncedMessage: Syncable {
    var id: String
    var sessionId: String
    var role: String
    var partsJson: String
    var tokenUsageJson: String?
    var reasoningContent: String?
    var streamInterruptCount: Int
    /// Best-effort hint only.
    var sortOrder: Int
    var createdAt: Date
    var updatedAt: Date
    /// Which model actually produced this message.
    var modelId: String?
    var modelDisplayName: String?
    var providerType: String?
    var providerInstanceId: String?

    static let syncMetadata: SyncTypeMetadata<SyncedMessage> = {
        typealias F = FieldDescriptor<SyncedMessage>
        return SyncTypeMetadata<SyncedMessage>(
            recordType: "MessageV2",
            idKeyPath: \SyncedMessage.id,
            scope: .perParent(parentType: "SessionV2", \SyncedMessage.sessionId),
            fields: [
                F.string("messageId",                 \SyncedMessage.id),
                F.string("sessionId",                 \SyncedMessage.sessionId),
                F.string("role",                      \SyncedMessage.role),
                F.string("partsJson",                 \SyncedMessage.partsJson),
                F.optionalString("tokenUsageJson",    \SyncedMessage.tokenUsageJson),
                F.optionalString("reasoningContent",  \SyncedMessage.reasoningContent),
                F.int("streamInterruptCount",         \SyncedMessage.streamInterruptCount),
                F.int("sortOrder",                    \SyncedMessage.sortOrder),
                F.date("createdAt",                   \SyncedMessage.createdAt),
                F.date("updatedAt",                   \SyncedMessage.updatedAt),
                F.optionalString("modelId",           \SyncedMessage.modelId),
                F.optionalString("modelDisplayName",  \SyncedMessage.modelDisplayName),
                F.optionalString("providerType",      \SyncedMessage.providerType),
                F.optionalString("providerInstanceId", \SyncedMessage.providerInstanceId),
            ],
            conflictPolicy: .lastWriteWinsByField(\SyncedMessage.updatedAt),
            version: 1
        )
    }()

    /// Builds a SyncedMessage from a RawMessage. `updatedAt` defaults to `createdAt` when the local DB does
    /// not track an explicit message updated_at column for this row (legacy rows pre-migration).
    static func from(_ m: RawMessage, updatedAt: Date) -> SyncedMessage {
        let partsJson: String = (try? String(data: JSONEncoder().encode(m.parts), encoding: .utf8)) ?? "[]"
        let tokenUsageJson: String? = m.tokenUsage.flatMap {
            (try? JSONEncoder().encode($0)).flatMap { String(data: $0, encoding: .utf8) }
        }
        return SyncedMessage(
            id: m.id,
            sessionId: m.sessionId,
            role: m.role.rawValue,
            partsJson: partsJson,
            tokenUsageJson: tokenUsageJson,
            reasoningContent: m.reasoningContent,
            streamInterruptCount: m.streamInterruptCount,
            sortOrder: m.sortOrder,
            createdAt: m.createdAt,
            updatedAt: updatedAt,
            modelId: m.modelId,
            modelDisplayName: m.modelDisplayName,
            providerType: m.providerType,
            providerInstanceId: m.providerInstanceId
        )
    }
}

// MARK: - SyncedCompactMarker

struct SyncedCompactMarker: Syncable {
    var id: String
    var sessionId: String
    var summary: String
    var firstKeptSortOrder: Int
    var compactedCount: Int
    var createdAt: Date
    var uiBoundarySortOrder: Int?
    var boundaryMessageId: String?
    var firstKeptMessageId: String?
    var lastCompactedMessageId: String?
    /// Marker schema version (see CompactMarker.version).
    var version: Int

    static let syncMetadata: SyncTypeMetadata<SyncedCompactMarker> = {
        typealias F = FieldDescriptor<SyncedCompactMarker>
        return SyncTypeMetadata<SyncedCompactMarker>(
            recordType: "CompactMarkerV2",
            idKeyPath: \SyncedCompactMarker.id,
            scope: .perParent(parentType: "SessionV2", \SyncedCompactMarker.sessionId),
            fields: [
                F.string("markerId",                     \SyncedCompactMarker.id),
                F.string("sessionId",                    \SyncedCompactMarker.sessionId),
                F.string("summary",                      \SyncedCompactMarker.summary),
                F.int("firstKeptSortOrder",              \SyncedCompactMarker.firstKeptSortOrder),
                F.int("compactedCount",                  \SyncedCompactMarker.compactedCount),
                F.date("createdAt",                      \SyncedCompactMarker.createdAt),
                F.optionalInt("uiBoundarySortOrder",     \SyncedCompactMarker.uiBoundarySortOrder),
                F.optionalString("boundaryMessageId",    \SyncedCompactMarker.boundaryMessageId),
                F.optionalString("firstKeptMessageId",   \SyncedCompactMarker.firstKeptMessageId),
                F.optionalString("lastCompactedMessageId", \SyncedCompactMarker.lastCompactedMessageId),
                F.int("markerVersion",                   \SyncedCompactMarker.version),
            ],
            conflictPolicy: .alwaysAccept,
            version: 1
        )
    }()

    static func from(_ m: CompactMarker) -> SyncedCompactMarker {
        SyncedCompactMarker(
            id: m.id,
            sessionId: m.sessionId,
            summary: m.summary,
            firstKeptSortOrder: m.firstKeptSortOrder,
            compactedCount: m.compactedCount,
            createdAt: m.createdAt,
            uiBoundarySortOrder: m.uiBoundarySortOrder,
            boundaryMessageId: m.boundaryMessageId,
            firstKeptMessageId: m.firstKeptMessageId,
            lastCompactedMessageId: m.lastCompactedMessageId,
            version: m.version
        )
    }
}

// MARK: - SyncedSessionFile

struct SyncedSessionFile: Syncable {
    var sessionId: String
    var relativePath: String
    var fileSize: Int
    var mimeType: String?
    /// composite identity - mirrors the v1 recordName format.
    var compositeKey: String { "\(sessionId):\(relativePath)" }
    var updatedAt: Date

    /// Local file URL referenced by this record.
    var fileURL: URL

    static let syncMetadata: SyncTypeMetadata<SyncedSessionFile> = {
        typealias F = FieldDescriptor<SyncedSessionFile>
        return SyncTypeMetadata<SyncedSessionFile>(
            recordType: "SessionFileV2",
            idKeyPath: \SyncedSessionFile.compositeKey,
            scope: .perParent(parentType: "SessionV2", \SyncedSessionFile.sessionId),
            fields: [
                F.string("sessionId",        \SyncedSessionFile.sessionId),
                F.string("relativePath",     \SyncedSessionFile.relativePath),
                F.int("fileSize",            \SyncedSessionFile.fileSize),
                F.optionalString("mimeType", \SyncedSessionFile.mimeType),
                F.date("updatedAt",          \SyncedSessionFile.updatedAt),
            ],
            conflictPolicy: .lastWriteWinsByServerEtag,
            version: 1
        )
    }()
}

// MARK: - SyncedSkill

struct SyncedSkill: Syncable {
    var id: String
    var name: String
    var description: String
    var version: String
    var importSource: String
    var isEnabled: Int
    var installedAt: Date
    var updatedAt: Date
    var bodyText: String?
    /// Local URL of the bundled ZIP (SKILL.md + scripts/ + references/ + assets/).
    var bundleZipURL: URL?

    static let syncMetadata: SyncTypeMetadata<SyncedSkill> = {
        typealias F = FieldDescriptor<SyncedSkill>
        return SyncTypeMetadata<SyncedSkill>(
            recordType: "SkillV2",
            idKeyPath: \SyncedSkill.id,
            scope: .global,
            fields: [
                F.string("skillId",           \SyncedSkill.id),
                F.string("name",              \SyncedSkill.name),
                F.string("description",       \SyncedSkill.description),
                F.string("version",           \SyncedSkill.version),
                F.string("importSource",      \SyncedSkill.importSource),
                F.int("isEnabled",            \SyncedSkill.isEnabled),
                F.date("installedAt",         \SyncedSkill.installedAt),
                F.date("updatedAt",           \SyncedSkill.updatedAt),
                F.optionalString("bodyText",  \SyncedSkill.bodyText),
            ],
            conflictPolicy: .lastWriteWinsByField(\SyncedSkill.updatedAt),
            version: 1
        )
    }()
}

// MARK: - SyncedProviderConfig

struct SyncedProviderConfig: Syncable {
    /// Constant id - only one ProviderConfig per app.
    var id: String = "provider-config"
    var configJson: String
    var secretsJsonBase64: String
    var updatedAt: Date

    static let syncMetadata: SyncTypeMetadata<SyncedProviderConfig> = {
        typealias F = FieldDescriptor<SyncedProviderConfig>
        return SyncTypeMetadata<SyncedProviderConfig>(
            recordType: "ProviderConfigV2",
            idKeyPath: \SyncedProviderConfig.id,
            scope: .global,
            fields: [
                F.string("configJson",   \SyncedProviderConfig.configJson),
                F.string("secretsJson",  \SyncedProviderConfig.secretsJsonBase64),
                F.date("updatedAt",      \SyncedProviderConfig.updatedAt),
            ],
            conflictPolicy: .lastWriteWinsByField(\SyncedProviderConfig.updatedAt),
            version: 1
        )
    }()
}

// MARK: - SyncedMCPServer (per-server record, current schema)
struct SyncedMCPServer: Syncable {
    var id: String
    var entryJson: String
    var createdAt: Date
    var updatedAt: Date

    static let syncMetadata: SyncTypeMetadata<SyncedMCPServer> = {
        typealias F = FieldDescriptor<SyncedMCPServer>
        return SyncTypeMetadata<SyncedMCPServer>(
            recordType: "MCPServerItem",
            idKeyPath: \SyncedMCPServer.id,
            scope: .global,
            fields: [
                F.string("serverName", \SyncedMCPServer.id),
                F.string("entryJson",  \SyncedMCPServer.entryJson),
                F.date("createdAt",    \SyncedMCPServer.createdAt),
                F.date("updatedAt",    \SyncedMCPServer.updatedAt),
            ],
            conflictPolicy: .lastWriteWinsByField(\SyncedMCPServer.updatedAt),
            version: 1
        )
    }()
}

// MARK: - SyncedProviderInstanceV3 / EntryV3 / GroupV3 (per-record v3 sync)

struct SyncedProviderInstanceV3: Syncable {
    var id: String
    var label: String
    var providerType: String
    var credentialType: String?
    var customBaseURL: String?
    /// 0/1 - keeps wire shape uniform with existing booleans on SyncedSession.memoryEnabled and
    /// SyncedSkill.isEnabled.
    var appendV1Suffix: Int
    var imageEndpointMode: String?
    var imageEndpointResolved: String?
    var isEnabled: Int
    var sortOrder: Int
    var secretBlob: String?
    var secretKind: String?
    var secretUpdatedAt: Date?
    var createdAt: Date
    var updatedAt: Date
    var extrasJson: String?
    var customUserAgent: String?
    /// 0/1 - Azure OpenAI mode (api-key auth + Azure URL).
    var azureMode: Int

    static let syncMetadata: SyncTypeMetadata<SyncedProviderInstanceV3> = {
        typealias F = FieldDescriptor<SyncedProviderInstanceV3>
        return SyncTypeMetadata<SyncedProviderInstanceV3>(
            recordType: "ProviderInstanceV3",
            idKeyPath: \SyncedProviderInstanceV3.id,
            scope: .global,
            fields: [
                F.string("label",                  \SyncedProviderInstanceV3.label),
                F.string("providerType",           \SyncedProviderInstanceV3.providerType),
                F.optionalString("credentialType", \SyncedProviderInstanceV3.credentialType),
                F.optionalString("customBaseURL",  \SyncedProviderInstanceV3.customBaseURL),
                F.int("appendV1Suffix",            \SyncedProviderInstanceV3.appendV1Suffix),
                F.optionalString("imageEndpointMode",     \SyncedProviderInstanceV3.imageEndpointMode),
                F.optionalString("imageEndpointResolved", \SyncedProviderInstanceV3.imageEndpointResolved),
                F.int("isEnabled",                 \SyncedProviderInstanceV3.isEnabled),
                F.int("sortOrder",                 \SyncedProviderInstanceV3.sortOrder),
                F.optionalString("secretBlob",     \SyncedProviderInstanceV3.secretBlob),
                F.optionalString("secretKind",     \SyncedProviderInstanceV3.secretKind),
                F.optionalDate("secretUpdatedAt",  \SyncedProviderInstanceV3.secretUpdatedAt),
                F.date("createdAt",                \SyncedProviderInstanceV3.createdAt),
                F.date("updatedAt",                \SyncedProviderInstanceV3.updatedAt),
                F.optionalString("extrasJson",     \SyncedProviderInstanceV3.extrasJson),
                F.optionalString("customUserAgent", \SyncedProviderInstanceV3.customUserAgent),
                F.int("azureMode",                 \SyncedProviderInstanceV3.azureMode),
            ],
            conflictPolicy: .lastWriteWinsByField(\SyncedProviderInstanceV3.updatedAt),
            version: 1
        )
    }()
}

struct SyncedProviderModelEntryV3: Syncable {
    /// Plan-X: this is the entry's random UUID = its DB primary key, not the composite key.
    var id: String
    var providerInstanceId: String
    var baseModelJson: String
    var overridesJson: String?
    var isCustom: Int
    var isHidden: Int
    var userModifiedAt: Date?
    var sortOrder: Int
    var updatedAt: Date
    var extrasJson: String?
    /// Transition field: the random uuid this entry had before migration, so a receiver can build
    /// legacyUuid→compositeKey and normalize old references.
    var legacyUuid: String?

    static let syncMetadata: SyncTypeMetadata<SyncedProviderModelEntryV3> = {
        typealias F = FieldDescriptor<SyncedProviderModelEntryV3>
        return SyncTypeMetadata<SyncedProviderModelEntryV3>(
            recordType: "ProviderModelEntryV3",
            idKeyPath: \SyncedProviderModelEntryV3.id,
            scope: .global,
            fields: [
                F.string("providerInstanceId",  \SyncedProviderModelEntryV3.providerInstanceId),
                F.string("baseModelJson",       \SyncedProviderModelEntryV3.baseModelJson),
                F.optionalString("overridesJson", \SyncedProviderModelEntryV3.overridesJson),
                F.int("isCustom",               \SyncedProviderModelEntryV3.isCustom),
                F.int("isHidden",               \SyncedProviderModelEntryV3.isHidden),
                F.optionalDate("userModifiedAt", \SyncedProviderModelEntryV3.userModifiedAt),
                F.int("sortOrder",              \SyncedProviderModelEntryV3.sortOrder),
                F.date("updatedAt",             \SyncedProviderModelEntryV3.updatedAt),
                F.optionalString("extrasJson",  \SyncedProviderModelEntryV3.extrasJson),
                F.optionalString("legacyUuid",  \SyncedProviderModelEntryV3.legacyUuid),
            ],
            conflictPolicy: .lastWriteWinsByField(\SyncedProviderModelEntryV3.updatedAt),
            version: 1
        )
    }()
}

struct SyncedProviderModelGroupV3: Syncable {
    var id: String
    var name: String
    var strategy: String
    var fallbackStrategy: String
    var defaultThinkingLevel: String?
    var contextLimitTokens: Int?
    var contextLimitRemembered: Int?
    var memberEntryIdsJson: String
    var sortOrder: Int
    var updatedAt: Date
    var extrasJson: String?
    /// JSON object {entryId: removedAtEpoch}.
    var removedMembersJson: String?

    static let syncMetadata: SyncTypeMetadata<SyncedProviderModelGroupV3> = {
        typealias F = FieldDescriptor<SyncedProviderModelGroupV3>
        return SyncTypeMetadata<SyncedProviderModelGroupV3>(
            recordType: "ProviderModelGroupV3",
            idKeyPath: \SyncedProviderModelGroupV3.id,
            scope: .global,
            fields: [
                F.string("name",                 \SyncedProviderModelGroupV3.name),
                F.string("strategy",             \SyncedProviderModelGroupV3.strategy),
                F.string("fallbackStrategy",     \SyncedProviderModelGroupV3.fallbackStrategy),
                F.optionalString("defaultThinkingLevel", \SyncedProviderModelGroupV3.defaultThinkingLevel),
                F.optionalInt("contextLimitTokens",      \SyncedProviderModelGroupV3.contextLimitTokens),
                F.optionalInt("contextLimitRemembered",  \SyncedProviderModelGroupV3.contextLimitRemembered),
                F.string("memberEntryIdsJson",   \SyncedProviderModelGroupV3.memberEntryIdsJson),
                F.int("sortOrder",               \SyncedProviderModelGroupV3.sortOrder),
                F.date("updatedAt",              \SyncedProviderModelGroupV3.updatedAt),
                F.optionalString("extrasJson",   \SyncedProviderModelGroupV3.extrasJson),
                F.optionalString("removedMembersJson", \SyncedProviderModelGroupV3.removedMembersJson),
            ],
            conflictPolicy: .lastWriteWinsByField(\SyncedProviderModelGroupV3.updatedAt),
            version: 1
        )
    }()
}

/// One USER-AUTHORED thinking rule.
struct SyncedProviderThinkingRuleV3: Syncable {
    var id: String
    var instanceId: String
    var sortOrder: Int
    var scopeKind: String
    var scopePattern: String?
    var wireFormatJson: String
    var echoField: String?
    var echoTiming: String?
    var label: String
    var createdAt: Date
    var updatedAt: Date

    static let syncMetadata: SyncTypeMetadata<SyncedProviderThinkingRuleV3> = {
        typealias F = FieldDescriptor<SyncedProviderThinkingRuleV3>
        return SyncTypeMetadata<SyncedProviderThinkingRuleV3>(
            recordType: "ProviderThinkingRuleV3",
            idKeyPath: \SyncedProviderThinkingRuleV3.id,
            scope: .global,
            fields: [
                F.string("instanceId",           \SyncedProviderThinkingRuleV3.instanceId),
                F.int("sortOrder",               \SyncedProviderThinkingRuleV3.sortOrder),
                F.string("scopeKind",            \SyncedProviderThinkingRuleV3.scopeKind),
                F.optionalString("scopePattern", \SyncedProviderThinkingRuleV3.scopePattern),
                F.string("wireFormatJson",       \SyncedProviderThinkingRuleV3.wireFormatJson),
                F.optionalString("echoField",    \SyncedProviderThinkingRuleV3.echoField),
                F.optionalString("echoTiming",   \SyncedProviderThinkingRuleV3.echoTiming),
                F.string("label",                \SyncedProviderThinkingRuleV3.label),
                F.date("createdAt",              \SyncedProviderThinkingRuleV3.createdAt),
                F.date("updatedAt",              \SyncedProviderThinkingRuleV3.updatedAt),
            ],
            conflictPolicy: .lastWriteWinsByField(\SyncedProviderThinkingRuleV3.updatedAt),
            version: 1
        )
    }()
}

/// One CK record per sub agent definition.
struct SyncedSubAgentV3: Syncable {
    var id: String
    var name: String
    var subAgentDescription: String
    var instructions: String
    var modelGroupId: String?
    /// ThinkingLevel raw value, nil = not set. `optionalString`, so a peer on an older build that sends no
    /// such key decodes as nil rather than throwing - no protocol version bump needed.
    var thinkingLevelOverride: String?
    /// 0/1 rather than Bool: the sync framework's FieldDescriptor offers string / int / date only, and
    /// adding a bool descriptor for one field would change shared infrastructure for no behavioural gain.
    var isBuiltIn: Int
    var sortOrder: Int
    var updatedAt: Date

    static let syncMetadata: SyncTypeMetadata<SyncedSubAgentV3> = {
        typealias F = FieldDescriptor<SyncedSubAgentV3>
        return SyncTypeMetadata<SyncedSubAgentV3>(
            recordType: "SubAgentV3",
            idKeyPath: \SyncedSubAgentV3.id,
            scope: .global,
            fields: [
                F.string("name",                 \SyncedSubAgentV3.name),
                F.string("description",          \SyncedSubAgentV3.subAgentDescription),
                F.string("instructions",         \SyncedSubAgentV3.instructions),
                F.optionalString("modelGroupId", \SyncedSubAgentV3.modelGroupId),
                F.optionalString("thinkingLevelOverride", \SyncedSubAgentV3.thinkingLevelOverride),
                F.int("isBuiltIn",               \SyncedSubAgentV3.isBuiltIn),
                F.int("sortOrder",               \SyncedSubAgentV3.sortOrder),
                F.date("updatedAt",              \SyncedSubAgentV3.updatedAt),
            ],
            conflictPolicy: .lastWriteWinsByField(\SyncedSubAgentV3.updatedAt),
            version: 1
        )
    }()
}

// MARK: - SyncedEnvVars (legacy whole-file record)
struct SyncedEnvVars: Syncable {
    /// Constant id - only one env-vars record per app.
    var id: String = "env-vars"
    var envVarsJson: String
    var envSecretsJsonBase64: String
    var updatedAt: Date

    static let syncMetadata: SyncTypeMetadata<SyncedEnvVars> = {
        typealias F = FieldDescriptor<SyncedEnvVars>
        return SyncTypeMetadata<SyncedEnvVars>(
            recordType: "EnvVarV2",
            idKeyPath: \SyncedEnvVars.id,
            scope: .global,
            fields: [
                F.string("envVarsJson",     \SyncedEnvVars.envVarsJson),
                F.string("envSecretsJson",  \SyncedEnvVars.envSecretsJsonBase64),
                F.date("updatedAt",         \SyncedEnvVars.updatedAt),
            ],
            conflictPolicy: .lastWriteWinsByField(\SyncedEnvVars.updatedAt),
            version: 1
        )
    }()
}

// MARK: - SyncedEnvVar (per-variable record, current schema)
struct SyncedEnvVar: Syncable {
    var id: String
    var key: String
    var valueB64: String
    var note: String
    var createdAt: Date
    var updatedAt: Date

    static let syncMetadata: SyncTypeMetadata<SyncedEnvVar> = {
        typealias F = FieldDescriptor<SyncedEnvVar>
        return SyncTypeMetadata<SyncedEnvVar>(
            recordType: "EnvVarItem",
            idKeyPath: \SyncedEnvVar.id,
            scope: .global,
            fields: [
                F.string("entryId",   \SyncedEnvVar.id),
                F.string("key",       \SyncedEnvVar.key),
                F.string("valueB64",  \SyncedEnvVar.valueB64),
                F.string("note",      \SyncedEnvVar.note),
                F.date("createdAt",   \SyncedEnvVar.createdAt),
                F.date("updatedAt",   \SyncedEnvVar.updatedAt),
            ],
            conflictPolicy: .lastWriteWinsByField(\SyncedEnvVar.updatedAt),
            version: 1
        )
    }()
}

// MARK: - SyncedEnvVarState [T-envvar-disable]
struct SyncedEnvVarState: Syncable {
    var id: String
    var key: String
    var enabled: Int
    var updatedAt: Date

    static let syncMetadata: SyncTypeMetadata<SyncedEnvVarState> = {
        typealias F = FieldDescriptor<SyncedEnvVarState>
        return SyncTypeMetadata<SyncedEnvVarState>(
            recordType: "EnvVarStateItem",
            idKeyPath: \SyncedEnvVarState.id,
            scope: .global,
            fields: [
                F.string("entryId",  \SyncedEnvVarState.id),
                F.string("key",      \SyncedEnvVarState.key),
                F.int("enabled",     \SyncedEnvVarState.enabled),
                F.date("updatedAt",  \SyncedEnvVarState.updatedAt),
            ],
            conflictPolicy: .lastWriteWinsByField(\SyncedEnvVarState.updatedAt),
            version: 1
        )
    }()
}

// MARK: - SyncedDevice

struct SyncedDevice: Syncable {
    var id: String
    var deviceName: String
    var lastSeen: Date
    var osVersion: String
    var uploadTypes: String
    /// App version code.
    var appVersion: Int

    static let syncMetadata: SyncTypeMetadata<SyncedDevice> = {
        typealias F = FieldDescriptor<SyncedDevice>
        return SyncTypeMetadata<SyncedDevice>(
            recordType: "SyncDeviceV2",
            idKeyPath: \SyncedDevice.id,
            scope: .global,
            fields: [
                F.string("deviceId",    \SyncedDevice.id),
                F.string("deviceName",  \SyncedDevice.deviceName),
                F.date("lastSeen",      \SyncedDevice.lastSeen),
                F.string("osVersion",   \SyncedDevice.osVersion),
                F.string("uploadTypes", \SyncedDevice.uploadTypes),
                F.int("appVersion",     \SyncedDevice.appVersion),
            ],
            conflictPolicy: .alwaysAccept,
            version: 1
        )
    }()
}

// MARK: - Bootstrap

/// Call once during app launch (before any sync activity) to register every Syncable type with the
/// singleton registry.
// MARK: - SyncedSoul (SOUL.md personality/identity file)
struct SyncedSoul: Syncable {
    /// Constant id - only one SOUL.md per app/account.
    var id: String = "soul"
    /// Full SOUL.md serialized text (yaml frontmatter + markdown body).
    var contentMarkdown: String
    var updatedAt: Date

    static let syncMetadata: SyncTypeMetadata<SyncedSoul> = {
        typealias F = FieldDescriptor<SyncedSoul>
        return SyncTypeMetadata<SyncedSoul>(
            recordType: "SoulV2",
            idKeyPath: \SyncedSoul.id,
            scope: .global,
            fields: [
                F.string("contentMarkdown", \SyncedSoul.contentMarkdown),
                F.date("updatedAt",          \SyncedSoul.updatedAt),
            ],
            conflictPolicy: .lastWriteWinsByField(\SyncedSoul.updatedAt),
            version: 1
        )
    }()
}

// MARK: - SyncedMemoryGlobal (GLOBAL.md singleton)
struct SyncedMemoryGlobal: Syncable {
    var id: String = "memory-global"
    var contentMarkdown: String
    var updatedAt: Date

    static let syncMetadata: SyncTypeMetadata<SyncedMemoryGlobal> = {
        typealias F = FieldDescriptor<SyncedMemoryGlobal>
        return SyncTypeMetadata<SyncedMemoryGlobal>(
            recordType: "MemoryGlobalV2",
            idKeyPath: \SyncedMemoryGlobal.id,
            scope: .global,
            fields: [
                F.string("contentMarkdown", \SyncedMemoryGlobal.contentMarkdown),
                F.date("updatedAt",          \SyncedMemoryGlobal.updatedAt),
            ],
            conflictPolicy: .lastWriteWinsByField(\SyncedMemoryGlobal.updatedAt),
            version: 1
        )
    }()
}

// MARK: - SyncedMemoryDaily (per-day daily log)
struct SyncedMemoryDaily: Syncable {
    var id: String
    var entriesJson: String
    var updatedAt: Date

    static let syncMetadata: SyncTypeMetadata<SyncedMemoryDaily> = {
        typealias F = FieldDescriptor<SyncedMemoryDaily>
        return SyncTypeMetadata<SyncedMemoryDaily>(
            recordType: "MemoryDailyV2",
            idKeyPath: \SyncedMemoryDaily.id,
            scope: .global,
            fields: [
                F.string("dateKey",     \SyncedMemoryDaily.id),
                F.string("entriesJson", \SyncedMemoryDaily.entriesJson),
                F.date("updatedAt",     \SyncedMemoryDaily.updatedAt),
            ],
            conflictPolicy: .lastWriteWinsByField(\SyncedMemoryDaily.updatedAt),
            version: 1
        )
    }()
}

// MARK: - SyncedFolder

/// Home-list session folder (FolderV2).
struct SyncedFolder: Syncable {
    var id: String
    var name: String
    var icon: String?
    var color: String?
    var origin: String
    var sortIndex: Int
    var pinnedAt: Date?
    var desc: String?
    var createdAt: Date
    var updatedAt: Date

    static let syncMetadata: SyncTypeMetadata<SyncedFolder> = {
        typealias F = FieldDescriptor<SyncedFolder>
        return SyncTypeMetadata<SyncedFolder>(
            recordType: "FolderV2",
            idKeyPath: \SyncedFolder.id,
            scope: .global,
            fields: [
                F.string("folderId",        \SyncedFolder.id),
                F.string("name",            \SyncedFolder.name),
                F.optionalString("icon",    \SyncedFolder.icon),
                F.optionalString("color",   \SyncedFolder.color),
                F.string("origin",          \SyncedFolder.origin),
                F.int("sortIndex",          \SyncedFolder.sortIndex),
                F.optionalDate("pinnedAt",  \SyncedFolder.pinnedAt),
                F.optionalString("desc",    \SyncedFolder.desc),
                F.date("createdAt",         \SyncedFolder.createdAt),
                F.date("updatedAt",         \SyncedFolder.updatedAt),
            ],
            conflictPolicy: .lastWriteWinsByField(\SyncedFolder.updatedAt),
            version: 1
        )
    }()

    static func from(_ f: ChatFolder) -> SyncedFolder {
        SyncedFolder(
            id: f.id, name: f.name, icon: f.icon, color: f.color,
            origin: f.origin, sortIndex: f.sortIndex, pinnedAt: f.pinnedAt,
            desc: f.desc,
            createdAt: f.createdAt, updatedAt: f.updatedAt
        )
    }
}

enum SyncedTypesBootstrap {
    static func registerAll() {
        let r = SyncableTypeRegistry.shared
        r.register(SyncedSession.self)
        r.register(SyncedMessage.self)
        r.register(SyncedCompactMarker.self)
        r.register(SyncedFolder.self)
        r.register(SyncedSessionFile.self)
        r.register(SyncedSkill.self)
        r.register(SyncedProviderConfig.self)
        r.register(SyncedMCPServer.self)
        r.register(SyncedProviderInstanceV3.self)
        r.register(SyncedProviderModelEntryV3.self)
        r.register(SyncedProviderModelGroupV3.self)
        r.register(SyncedProviderThinkingRuleV3.self)
        r.register(SyncedSubAgentV3.self)
        r.register(SyncedEnvVars.self)
        r.register(SyncedEnvVar.self)
        r.register(SyncedEnvVarState.self)
        r.register(SyncedDevice.self)
        r.register(SyncedSoul.self)
        r.register(SyncedMemoryGlobal.self)
        r.register(SyncedMemoryDaily.self)
    }
}
