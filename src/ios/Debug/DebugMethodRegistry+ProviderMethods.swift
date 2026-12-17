//
//  DebugMethodRegistry+ProviderMethods.swift
//  PsycheApp (split from DebugMethodRegistry.swift)
//

#if DEBUG
import Foundation

extension DebugMethodRegistry {
    static let providerMethods: [MethodSpec] = [
        MethodSpec(
            name: "provider.types",
            description: "List all supported provider types and their accepted-field schemas.",
            params: [],
            returns: "{types: [{id, displayName, supportedCredentials, customBaseURLSupported, builtInModelIds, ...}]}",
            example: [:]
        ),
        MethodSpec(
            name: "provider.instances.list",
            description: "List configured provider instances. Credential material is never returned.",
            params: [
                ParamSpec(name: "includeDisabled", type: "bool", required: false, default: true, description: "If false, omit instances with isEnabled=false."),
            ],
            returns: "{count, instances:[{id, label, providerType, customBaseURL, hasCredential, modelEntryCount, ...}]}",
            example: ["includeDisabled": false]
        ),
        MethodSpec(
            name: "provider.instances.create",
            description: "Add a new provider instance. apiKey is stored in the iOS Keychain.",
            params: [
                ParamSpec(name: "providerType", type: "string", required: true, default: nil, description: "One of openAI, anthropic, gemini, antigravity, openRouter, openAIResponses."),
                ParamSpec(name: "label", type: "string", required: true, default: nil, description: "User-visible name."),
                ParamSpec(name: "credentialType", type: "string", required: false, default: "apiKey", description: "apiKey or oauth."),
                ParamSpec(name: "apiKey", type: "string", required: false, default: nil, description: "Required when credentialType=apiKey. Write-only."),
                ParamSpec(name: "oauthToken", type: "string", required: false, default: nil, description: "Manual OAuth token (for types that support it). Write-only."),
                ParamSpec(name: "customBaseURL", type: "string", required: false, default: nil, description: "Optional proxy / OpenAI-compatible base URL."),
                ParamSpec(name: "appendV1Suffix", type: "bool", required: false, default: true, description: "Whether the provider should auto-append /v1 to customBaseURL."),
                ParamSpec(name: "isEnabled", type: "bool", required: false, default: true, description: "Create in enabled state."),
                ParamSpec(name: "seedBuiltInModels", type: "bool", required: false, default: true, description: "Seed the type's built-in models. Best-effort hint — false does not prevent the API model fetch."),
            ],
            returns: "{instance: {...}}",
            example: ["providerType": "openAI", "label": "DeepSeek", "apiKey": "sk-…", "customBaseURL": "https://api.deepseek.com"]
        ),
        MethodSpec(
            name: "provider.instances.update",
            description: "Patch fields on a provider instance. Pass apiKey=\"\" to clear the stored key.",
            params: [
                ParamSpec(name: "instanceId", type: "string", required: true, default: nil, description: "Target instance UUID."),
                ParamSpec(name: "label", type: "string", required: false, default: nil, description: "New display name."),
                ParamSpec(name: "apiKey", type: "string", required: false, default: nil, description: "Replace stored API key. Empty string clears it."),
                ParamSpec(name: "oauthToken", type: "string", required: false, default: nil, description: "Replace manual OAuth token."),
                ParamSpec(name: "customBaseURL", type: "string", required: false, default: nil, description: "New base URL. Pass null to revert to default."),
                ParamSpec(name: "appendV1Suffix", type: "bool", required: false, default: nil, description: "Update suffix behavior."),
                ParamSpec(name: "isEnabled", type: "bool", required: false, default: nil, description: "Enable or disable."),
                ParamSpec(name: "imageEndpointMode", type: "string", required: false, default: nil, description: "auto | images_generations | chat_completions. Forces a specific endpoint for image-output models on this instance."),
                ParamSpec(name: "imageEndpointResolved", type: "string", required: false, default: nil, description: "Manually set/clear the auto-mode cache. Pass null to clear so the next call re-probes."),
            ],
            returns: "{instance: {...}}",
            example: ["instanceId": "pi_xyz", "imageEndpointMode": "chat_completions"]
        ),
        MethodSpec(
            name: "provider.instances.delete",
            description: "Remove a provider instance, its model entries, and its credentials.",
            params: [
                ParamSpec(name: "instanceId", type: "string", required: true, default: nil, description: "Target instance UUID."),
                ParamSpec(name: "confirm", type: "bool", required: true, default: nil, description: "Must be true. Guards against accidental deletion."),
            ],
            returns: "{instanceId, deletedModelEntries, affectedSessionBindings}",
            example: ["instanceId": "pi_xyz", "confirm": true]
        ),
        MethodSpec(
            name: "provider.models.list",
            description: "List model entries for a specific provider instance.",
            params: [
                ParamSpec(name: "instanceId", type: "string", required: true, default: nil, description: "Target instance UUID."),
                ParamSpec(name: "includeHidden", type: "bool", required: false, default: false, description: "Include entries the user has hidden from the picker."),
            ],
            returns: "{instanceId, count, entries:[{id, modelId, displayName, isCustom, isHidden, overrides, ...}]}",
            example: ["instanceId": "pi_xyz"]
        ),
        MethodSpec(
            name: "provider.thinkingRules.list",
            description: "List a provider's thinking rules — user-authored (custom) and built-in.",
            params: [
                ParamSpec(name: "instanceId", type: "string", required: true, default: nil, description: "Target instance UUID."),
            ],
            returns: "{instanceId, custom:[rule], builtIn:[rule]}",
            example: ["instanceId": "pi_xyz"]
        ),
        MethodSpec(
            name: "provider.thinkingRules.add",
            description: "Create or update ONE user thinking rule via the same store API the UI uses.",
            params: [
                ParamSpec(name: "instanceId", type: "string", required: true, default: nil, description: "Target instance UUID."),
                ParamSpec(name: "label", type: "string", required: true, default: nil, description: "Rule name."),
                ParamSpec(name: "wireFormat", type: "object", required: true, default: nil, description: "Encoded ThinkingWireFormat, e.g. {\"kind\":\"omitEverything\"}."),
                ParamSpec(name: "pattern", type: "string", required: false, default: nil, description: "Model glob. Omit for all models."),
                ParamSpec(name: "sortOrder", type: "int", required: false, default: "0", description: "Position; lower evaluates first."),
                ParamSpec(name: "id", type: "string", required: false, default: nil, description: "Pass an existing id to update in place."),
            ],
            returns: "{ok, id, instanceId}",
            example: ["instanceId": "pi_xyz", "label": "test", "pattern": "*deepseek-v4*", "wireFormat": ["kind": "omitEverything"]]
        ),
        MethodSpec(
            name: "provider.thinkingRules.delete",
            description: "Delete one user thinking rule by id.",
            params: [
                ParamSpec(name: "instanceId", type: "string", required: true, default: nil, description: "Target instance UUID."),
                ParamSpec(name: "id", type: "string", required: true, default: nil, description: "Rule id from thinkingRules.list."),
            ],
            returns: "{ok, id}",
            example: ["instanceId": "pi_xyz", "id": "..."]
        ),
        MethodSpec(
            name: "provider.thinkingRules.resolve",
            description: "Resolve (model, level) through the real resolver and return the emitted body + trace.",
            params: [
                ParamSpec(name: "instanceId", type: "string", required: true, default: nil, description: "Target instance UUID."),
                ParamSpec(name: "modelId", type: "string", required: true, default: nil, description: "Model id to resolve for."),
                ParamSpec(name: "level", type: "string", required: false, default: "high", description: "off|low|medium|high|xhigh|max|ultra."),
                ParamSpec(name: "maxTokens", type: "int", required: false, default: "8192", description: "For budget-shaped formats."),
                ParamSpec(name: "offEffort", type: "string", required: false, default: nil, description: "Vendor off tier, when simulating one."),
            ],
            returns: "{modelId, level, body, trace:{rule, kind, source, emittedKeys}}",
            example: ["instanceId": "pi_xyz", "modelId": "deepseek-v4-flash", "level": "high"]
        ),
        MethodSpec(
            name: "provider.models.add",
            description: "Add a custom model entry to an instance.",
            params: [
                ParamSpec(name: "instanceId", type: "string", required: true, default: nil, description: "Target instance UUID."),
                ParamSpec(name: "modelId", type: "string", required: true, default: nil, description: "API model ID (e.g. \"deepseek-v4-pro\")."),
                ParamSpec(name: "displayName", type: "string", required: false, default: nil, description: "Defaults to a prettified modelId."),
                ParamSpec(name: "contextWindow", type: "int", required: false, default: nil, description: "Tokens."),
                ParamSpec(name: "maxOutputTokens", type: "int", required: false, default: nil, description: "Tokens."),
                ParamSpec(name: "supportsReasoning", type: "bool", required: false, default: nil, description: "Tri-state — pass null to leave unknown."),
                ParamSpec(name: "supportsImageInput", type: "bool", required: false, default: nil, description: "Modality flag."),
                ParamSpec(name: "supportsImageOutput", type: "bool", required: false, default: nil, description: "Modality flag."),
            ],
            returns: "Same shape as one entries[] item in provider.models.list.",
            example: ["instanceId": "pi_xyz", "modelId": "deepseek-v4-pro", "supportsReasoning": true]
        ),
        MethodSpec(
            name: "provider.models.update",
            description: "Patch a model entry's overrides (displayName, maxOutputTokens) or visibility.",
            params: [
                ParamSpec(name: "entryId", type: "string", required: true, default: nil, description: "Target entry UUID."),
                ParamSpec(name: "displayName", type: "string", required: false, default: nil, description: "Override visible name. Pass null to clear."),
                ParamSpec(name: "maxOutputTokens", type: "int", required: false, default: nil, description: "Override output limit. Pass null to clear."),
                ParamSpec(name: "isHidden", type: "bool", required: false, default: nil, description: "Toggle picker visibility."),
            ],
            returns: "Updated entry in provider.models.list shape.",
            example: ["entryId": "entry_123", "displayName": "DeepSeek (Pro)"]
        ),
        MethodSpec(
            name: "provider.models.delete",
            description: "Remove a custom model entry. Built-in entries cannot be deleted — hide instead.",
            params: [
                ParamSpec(name: "entryId", type: "string", required: true, default: nil, description: "Target entry UUID."),
                ParamSpec(name: "confirm", type: "bool", required: true, default: nil, description: "Must be true."),
            ],
            returns: "{entryId, deleted, affectedSessionBindings}",
            example: ["entryId": "entry_123", "confirm": true]
        ),
        MethodSpec(
            name: "provider.models.setModality",
            description: "Override modality flags on an entry's baseModel. Use to fix mis-classified entries (e.g. gpt-image-2 lacking imageOutput).",
            params: [
                ParamSpec(name: "entryId", type: "string", required: true, default: nil, description: "Target entry UUID."),
                ParamSpec(name: "imageInput", type: "bool", required: false, default: nil, description: "Toggle imageInput flag."),
                ParamSpec(name: "imageOutput", type: "bool", required: false, default: nil, description: "Toggle imageOutput flag."),
                ParamSpec(name: "audioInput", type: "bool", required: false, default: nil, description: "Toggle audioInput flag."),
                ParamSpec(name: "audioOutput", type: "bool", required: false, default: nil, description: "Toggle audioOutput flag."),
                ParamSpec(name: "videoInput", type: "bool", required: false, default: nil, description: "Toggle videoInput flag."),
                ParamSpec(name: "videoOutput", type: "bool", required: false, default: nil, description: "Toggle videoOutput flag."),
                ParamSpec(name: "pdfInput", type: "bool", required: false, default: nil, description: "Toggle pdfInput flag."),
                ParamSpec(name: "textInput", type: "bool", required: false, default: nil, description: "Toggle textInput flag."),
                ParamSpec(name: "textOutput", type: "bool", required: false, default: nil, description: "Toggle textOutput flag."),
            ],
            returns: "Updated entry in provider.models.list shape.",
            example: ["entryId": "entry_123", "imageOutput": true]
        ),
        MethodSpec(
            name: "provider.models.setAgentLoop",
            description: "Toggle whether a model entry is exposed to the in-shell `psyche-model-use` agent.",
            params: [
                ParamSpec(name: "entryId", type: "string", required: true, default: nil, description: "Target entry UUID."),
                ParamSpec(name: "inLoop", type: "bool", required: true, default: nil, description: "true = expose to agent loop; false = remove."),
            ],
            returns: "{entryId, inLoop}",
            example: ["entryId": "entry_123", "inLoop": true]
        ),
        MethodSpec(
            name: "provider.models.refresh",
            description: "Re-query the provider's /v1/models (or equivalent) and merge into the local entry list.",
            params: [
                ParamSpec(name: "instanceId", type: "string", required: true, default: nil, description: "Target instance UUID."),
            ],
            returns: "{instanceId, source (vendor|built-in|models.dev|kept), vendorError (string|null), listed, added, removed, unlisted, updated, disappeared, total, durationMs}",
            example: ["instanceId": "pi_xyz"]
        ),
        MethodSpec(
            name: "provider.export",
            description: "Export a provider instance (config + models + stored API key) as a portable JSON envelope. Mirrors the in-app Share button. The API key is base64-wrapped to survive JSON string escaping; this is NOT a security boundary — callers of the 5321 RPC are trusted.",
            params: [
                ParamSpec(name: "instanceId", type: "string", required: true, default: nil, description: "Target instance UUID."),
            ],
            returns: "{version, exportedAt, platform, instanceId, instanceLabel, config:{providerType, label, credentialType, apiKey?, customBaseURL?, models:[...]}}",
            example: ["instanceId": "pi_xyz"]
        ),
        MethodSpec(
            name: "provider.import",
            description: "Import a provider instance from a JSON document produced by `provider.export` or the in-app Share button. Accepts either the wrapped envelope or the raw legacy config JSON for cross-platform compatibility. Always assigns a new instance UUID; duplicate labels are auto-suffixed.",
            params: [
                ParamSpec(name: "configJson", type: "string", required: true, default: nil, description: "Either the {version,config:{...}} envelope or the raw legacy config JSON."),
            ],
            returns: "{instanceId, instanceLabel, modelEntryCount, success}",
            example: ["configJson": "{\"version\":1,\"config\":{...}}"]
        ),

        // MARK: psyche-config (remote CLI driver)
        MethodSpec(
            name: "config.get",
            description: "Read one psyche-config path through the real ConfigOffloadBridge — identical to `psyche-config get <path>` in the iSH guest. Works for flat fields, collection children (`<base>.<id>.<leaf>`) and read-only aggregates.",
            params: [
                ParamSpec(name: "path", type: "string", required: true, default: nil, description: "Registered path, e.g. `thinkingrules` or `thinkingrules.<instanceId>:<ruleId>.scope`."),
                ParamSpec(name: "filter", type: "string", required: false, default: nil, description: "Whitespace-split AND terms, matched case-insensitively against each array element's JSON."),
                ParamSpec(name: "page", type: "int", required: false, default: "0", description: "1-based page for array values."),
                ParamSpec(name: "pageSize", type: "int", required: false, default: "20", description: "Max 100."),
            ],
            returns: "The bridge envelope verbatim: {ok, value, …} or {ok:false, error, reason}",
            example: ["path": "thinkingrules"]
        ),
        MethodSpec(
            name: "config.set",
            description: "Write psyche-config path(s) through the real write batch — the same code path as `psyche-config set`, including collection add/remove (`<base>.add` / `<base>.remove`) and array append. By DEFAULT this triggers the on-device confirmation sheet and blocks until it is answered (120s gate timeout); pass skipConfirmation to bypass it for unattended runs.",
            params: [
                ParamSpec(name: "path", type: "string", required: false, default: nil, description: "Single-write path. Use `items` for a batch."),
                ParamSpec(name: "value_json", type: "string", required: false, default: "null", description: "Value as a JSON STRING, matching the CLI's argv contract (a string value is \"\\\"abc\\\"\")."),
                ParamSpec(name: "items", type: "array", required: false, default: nil, description: "Batch form: [{path, value_json}, …]."),
                ParamSpec(name: "caption", type: "string", required: false, default: "debug rpc config.set", description: "Shown on the confirmation sheet and stored in the audit row."),
                ParamSpec(name: "actor", type: "string", required: false, default: "agent", description: "Audit actor."),
                ParamSpec(name: "skipConfirmation", type: "bool", required: false, default: "false", description: "Bypass the confirmation sheet. DEBUG-only."),
            ],
            returns: "{ok, applied:[{path,display_name,old,new}], audit_ids, user_message} or an error envelope",
            example: ["path": "thinkingrules.add", "value_json": "{\"provider\":\"<uuid>\",\"label\":\"my rule\",\"wire_format\":{\"kind\":\"reasoningEffort\"}}"]
        ),
        MethodSpec(
            name: "config.topics",
            description: "Every registered psyche-config topic — the index `psyche-config --help` prints. Use it to confirm a collection is actually registered.",
            params: [],
            returns: "{topics:[string]}",
            example: [:]
        ),
        MethodSpec(
            name: "config.topicHelp",
            description: "Field schema for one topic, as `psyche-config <topic> --help` prints it. This is how the writable paths of a collection are discovered.",
            params: [
                ParamSpec(name: "topic", type: "string", required: true, default: nil, description: "Topic name, e.g. `thinkingrules`."),
            ],
            returns: "{topic, fields:[{path, display_name, description, type, access, risk}]}",
            example: ["topic": "thinkingrules"]
        ),
        MethodSpec(
            name: "config.audit",
            description: "Recent psyche-config audit rows, to prove a write was recorded with the expected actor/status rather than merely returning ok.",
            params: [
                ParamSpec(name: "limit", type: "int", required: false, default: "20", description: "Max rows."),
                ParamSpec(name: "scope", type: "string", required: false, default: nil, description: "Optional scope filter."),
            ],
            returns: "{ok, entries:[…]}",
            example: ["limit": 5]
        ),

        // MARK: Group management
        MethodSpec(
            name: "provider.groups.list",
            description: "List all configured model groups with their members and routing strategies.",
            params: [
                ParamSpec(name: "includeMembers", type: "bool", required: false, default: true, description: "Include resolved member entry summaries."),
            ],
            returns: "{defaultGroupId, count, groups:[{id, name, strategy, memberEntryIds, isDefault, members?, ...}]}",
            example: [:]
        ),
        MethodSpec(
            name: "provider.groups.create",
            description: "Create a new model group.",
            params: [
                ParamSpec(name: "name", type: "string", required: true, default: nil, description: "Display name."),
                ParamSpec(name: "memberEntryIds", type: "[string]", required: false, default: nil, description: "Initial members. Order matters for fallback strategy."),
                ParamSpec(name: "strategy", type: "string", required: false, default: "fallback", description: "fallback or loadBalance."),
                ParamSpec(name: "fallbackStrategy", type: "string", required: false, default: "limited", description: "limited (only on provider errors) or always (any error). Only meaningful when strategy=fallback."),
                ParamSpec(name: "defaultThinkingLevel", type: "string", required: false, default: nil, description: "off | low | medium | high | xhigh."),
                ParamSpec(name: "contextLimitTokens", type: "int", required: false, default: nil, description: "Context override for sessions bound to this group."),
            ],
            returns: "{group: {...}}",
            example: ["name": "Coding", "memberEntryIds": ["entry_a", "entry_b"], "strategy": "fallback"]
        ),
        MethodSpec(
            name: "provider.groups.update",
            description: "Patch fields on an existing group. Omitted fields are untouched.",
            params: [
                ParamSpec(name: "groupId", type: "string", required: true, default: nil, description: "Target group UUID."),
                ParamSpec(name: "name", type: "string", required: false, default: nil, description: "New name."),
                ParamSpec(name: "memberEntryIds", type: "[string]", required: false, default: nil, description: "Replace members. Pass [] to clear all."),
                ParamSpec(name: "strategy", type: "string", required: false, default: nil, description: "fallback or loadBalance."),
                ParamSpec(name: "fallbackStrategy", type: "string", required: false, default: nil, description: "limited or always."),
                ParamSpec(name: "defaultThinkingLevel", type: "string", required: false, default: nil, description: "Set thinking-level default. Pass null to clear."),
                ParamSpec(name: "contextLimitTokens", type: "int", required: false, default: nil, description: "Context override. Pass null to revert."),
            ],
            returns: "{group: {...}}",
            example: ["groupId": "grp_xyz", "name": "Coding (V2)"]
        ),
        MethodSpec(
            name: "provider.groups.delete",
            description: "Delete a model group. Sessions bound to it fall back to the default on next use.",
            params: [
                ParamSpec(name: "groupId", type: "string", required: true, default: nil, description: "Target group UUID."),
                ParamSpec(name: "confirm", type: "bool", required: true, default: nil, description: "Must be true."),
            ],
            returns: "{groupId, deleted, wasDefault, affectedSessionBindings}",
            example: ["groupId": "grp_xyz", "confirm": true]
        ),
        MethodSpec(
            name: "provider.groups.setDefault",
            description: "Set or clear the global default model group used by new sessions.",
            params: [
                ParamSpec(name: "groupId", type: "string", required: true, default: nil, description: "Target group UUID. Pass null to clear the default."),
            ],
            returns: "{defaultGroupId}",
            example: ["groupId": "grp_xyz"]
        ),
        MethodSpec(
            name: "provider.groups.setAgentLoop",
            description: "Toggle whether a group is exposed to the in-shell psyche-model-use agent.",
            params: [
                ParamSpec(name: "groupId", type: "string", required: true, default: nil, description: "Target group UUID."),
                ParamSpec(name: "inLoop", type: "bool", required: true, default: nil, description: "true = expose; false = remove."),
            ],
            returns: "{groupId, inLoop}",
            example: ["groupId": "grp_xyz", "inLoop": true]
        ),
    ]
}
#endif
