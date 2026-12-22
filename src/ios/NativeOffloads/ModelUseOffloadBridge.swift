//
//  ModelUseOffloadBridge.swift
//  Psyche
//

import Foundation
import os.log
import UIKit
import UniformTypeIdentifiers

private let logger = AppLogger(category: "ModelUseOffload")

@objc public class ModelUseOffloadBridge: NSObject {

    private static let noModelsHint = "No models available. Go to Settings > Model Groups to add models that the agent can use."

    // MARK: - List Models

    @MainActor
    @objc public static func listModels(provider providerFilter: String?,
                                         modalityFilter: String?,
                                         showAll: Bool) -> NSDictionary {
        let store = ProviderConfigStore.shared
        var entries = store.resolvedAgentLoopEntries

        if let modalityFilter, !modalityFilter.isEmpty {
            entries = Self.filterByModality(entries, filter: modalityFilter)
        }

        let models = entries.map { Self.entryDict($0, store: store) }
        var result: [String: Any] = ["models": models, "count": models.count]
        if models.isEmpty {
            result["hint"] = Self.noModelsHint
        } else {
            result["usage"] = Self.usageHint
        }
        return result as NSDictionary
    }

    // MARK: - Search Models

    @MainActor
    @objc public static func searchModels(query: String,
                                           modalityFilter: String?,
                                           showAll: Bool) -> NSDictionary {
        let store = ProviderConfigStore.shared
        let q = query.lowercased()

        let pool = store.resolvedAgentLoopEntries
            .filter { store.instance(for: $0.providerInstanceId)?.isEnabled == true }

        var matches = pool.filter { entry in
            entry.model.id.lowercased().contains(q)
                || entry.model.displayName.lowercased().contains(q)
                || entry.model.provider.lowercased().contains(q)
        }

        if let modalityFilter, !modalityFilter.isEmpty {
            matches = Self.filterByModality(matches, filter: modalityFilter)
        }

        let models = matches.map { Self.entryDict($0, store: store) }
        var result: [String: Any] = ["models": models, "count": models.count, "query": query]
        if models.isEmpty {
            result["hint"] = Self.noModelsHint
        } else {
            result["usage"] = Self.usageHint
        }
        return result as NSDictionary
    }

    /// Hint string appended to non-empty list/search results so the agent knows exactly how to invoke a
    /// model.
    private static let usageHint =
        "To invoke a model, pass `--model <model_id>` to `psyche-model-use run`. " +
        "If multiple providers expose the same `model_id`, disambiguate either with " +
        "`--model <instance_label>/<model_id>` (e.g. `--model deepseek/deepseek-v4-flash`) " +
        "or with `--model <model_id> --provider <instance_label>` " +
        "(e.g. `--model deepseek-v4-flash --provider deepseek`). " +
        "The opaque `entry_id` (UUID) is also accepted. " +
        "Capabilities by modality (run without --model, or inspect a model's `hint` field, " +
        "for the exact JSON shape): text generation, image generation, image-to-image, " +
        "image editing, audio (TTS/STT), embeddings. " +
        "Topics/params you can pass per call: messages, generation_config (size/quality/n/" +
        "aspect_ratio/image_size), image_endpoint, and — for OpenAI-compatible image models — " +
        "PASSTHROUGH via `extra_body`, `extra_headers`, `endpoint_path`, or any unknown " +
        "top-level field (forwarded verbatim; enables provider-specific params like Seedream " +
        "image-to-image). Read the target model's `hint` for concrete examples."

    // MARK: - Entry Serialization

    @MainActor
    private static func entryDict(_ entry: ModelEntry, store: ProviderConfigStore) -> [String: Any] {
        let instance = store.instance(for: entry.providerInstanceId)
        let caps = entry.model.capabilities
        let modality = caps.supportedModalities
        var supported: [String] = []
        if modality.contains(.textInput)   { supported.append("text_input") }
        if modality.contains(.textOutput)  { supported.append("text_output") }
        if modality.contains(.imageInput)  { supported.append("image_input") }
        if modality.contains(.pdfInput)    { supported.append("pdf_input") }
        if modality.contains(.audioInput)  { supported.append("audio_input") }
        if modality.contains(.videoInput)  { supported.append("video_input") }
        if modality.contains(.imageOutput) { supported.append("image_output") }
        if modality.contains(.audioOutput) { supported.append("audio_output") }
        if modality.contains(.videoOutput) { supported.append("video_output") }
        var dict: [String: Any] = [
            "entry_id": entry.id,
            "model_id": entry.model.id,
            "display_name": entry.model.displayName,
            "provider": entry.model.provider,
            "instance_label": instance?.label ?? "unknown",
            "provider_type": instance?.providerType.displayName ?? "unknown",
            "modalities": supported,
            "context_window": entry.model.contextWindowTokens,
        ]
        if modality.contains(.imageOutput), let instance, instance.supportsImageEndpointSetting {
            dict["image_endpoint_mode"] = instance.imageEndpointMode.rawValue
            if let resolved = instance.imageEndpointResolved {
                dict["image_endpoint_resolved"] = resolved.rawValue
            }
        }
        return dict
    }

    // MARK: - Modality Filtering

    private static func filterByModality(_ entries: [ModelEntry], filter: String) -> [ModelEntry] {
        let required = parseModalityFilter(filter)
        guard !required.isEmpty else { return entries }
        return entries.filter { entry in
            let modality = entry.model.capabilities.supportedModalities
            return required.isSubset(of: modality)
        }
    }

    private static func parseModalityFilter(_ filter: String) -> ModelModality {
        var result = ModelModality()
        let terms = filter.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        for term in terms {
            switch term {
            case "text":            result.insert(.textInput); result.insert(.textOutput)
            case "text_input":      result.insert(.textInput)
            case "text_output":     result.insert(.textOutput)
            case "image", "image_input", "vision":
                                    result.insert(.imageInput)
            case "image_output", "image_gen":
                                    result.insert(.imageOutput)
            case "pdf", "pdf_input":
                                    result.insert(.pdfInput)
            case "audio", "audio_input":
                                    result.insert(.audioInput)
            case "audio_output", "audio_gen", "tts":
                                    result.insert(.audioOutput)
            case "video", "video_input":
                                    result.insert(.videoInput)
            case "video_output", "video_gen":
                                    result.insert(.videoOutput)
            case "multimodal":      result = .fullMultimodal
            default: break
            }
        }
        return result
    }

    // MARK: - Transient-error retry

    /// Bounded exponential-backoff retry for `LLMError.transientError` - the error providers already throw
    /// for vendor-side temporary failures (Gemini marks 500/502/503/504/529 as transient; other providers
    /// use the same case).
    static func withTransientRetry<T>(
        label: String,
        maxRetries: Int = 5,
        initialDelaySeconds: Double = 2,
        canRetry: @escaping () -> Bool = { true },
        sleeper: (UInt64) async -> Void = { try? await Task.sleep(nanoseconds: $0) },
        operation: () async throws -> T
    ) async rethrows -> T {
        var attempt = 0
        while true {
            do {
                return try await operation()
            } catch let error as LLMError {
                guard case .transientError(let message, _) = error,
                      attempt < maxRetries,
                      canRetry() else { throw error }
                attempt += 1
                let delaySeconds = initialDelaySeconds * pow(2.0, Double(attempt - 1))
                logger.warning("[ModelUseRetry] \(label): transient provider error — retry \(attempt)/\(maxRetries) in \(Int(delaySeconds))s: \(message.prefix(200))")
                await sleeper(UInt64(delaySeconds * 1_000_000_000))
            }
        }
    }

    // MARK: - Run Model

    @objc public static func runModel(idOrName modelIdOrName: String,
                                       providerFilter: String?,
                                       inputJSON: String,
                                       systemPrompt: String?,
                                       maxTokens: Int,
                                       temperature: Double,
                                       outputHostPath: String?,
                                       streamFd: Int32,
                                       fsContext: UInt64,
                                       completion: @escaping ([String: Any]?, String?) -> Void) {
        let caller = ISHExecutionCoordinator.callerSessionId(fsContext: fsContext)
        logger.info("[ModelUse] run caller=\(caller.sid?.prefix(8) ?? "nil") via=\(caller.source)")
        Task {
            do {
                let result = try await performRun(
                    modelIdOrName: modelIdOrName,
                    providerFilter: providerFilter,
                    inputJSON: inputJSON,
                    systemPrompt: systemPrompt,
                    maxTokens: maxTokens,
                    temperature: temperature,
                    outputHostPath: outputHostPath,
                    streamFd: streamFd,
                    callerSid: caller.sid
                )
                completion(result, nil)
            } catch {
                logger.error("Model run failed: \(error)")
                let base = error.localizedDescription
                let hint = await Self.imageParamHint(forModelIdOrName: modelIdOrName)
                let combined = hint.isEmpty ? base : "\(base)\n\n\(hint)"
                completion(nil, combined)
            }
        }
    }

    /// If the target model is an image_output model, return a one-paragraph hint listing the params it
    /// actually accepts.
    private static func imageParamHint(forModelIdOrName idOrName: String) async -> String {
        guard let entry = try? await resolveModelEntry(idOrName) else { return "" }
        guard entry.model.capabilities.supportedModalities.contains(.imageOutput) else {
            return ""
        }
        let providerType: ProviderType? = await MainActor.run {
            ProviderConfigStore.shared.instance(for: entry.providerInstanceId)?.providerType
        }
        switch providerType {
        case .gemini, .antigravity:
            return """
            Hint — \(entry.model.displayName) is a Gemini image model. Pass image params under \
            `generation_config` in the input JSON:
              aspect_ratio       "1:1" | "16:9" | "9:16" | "4:3" | "3:4"
              image_size         "512px" | "1K" | "2K" | "4K"
              number_of_images   1-4
              person_generation  "DONT_ALLOW" | "ALLOW_ADULT"
            Example:
              {"messages":[{"role":"user","content":"<prompt>"}],
               "generation_config":{"aspect_ratio":"16:9","image_size":"2K"}}
            """
        case .unsupported:
            return ""
        case .openAI, .openAIResponses, .openRouter, .xAI, .kimiCode, .githubCopilot:
            return """
            Hint — \(entry.model.displayName) is an OpenAI-compatible image model. Use the same \
            messages format as text models: put the prompt in the user message and image params \
            under `generation_config`:
              n         integer, number of images (default 1)
              size      "1024x1024" | "1792x1024" | "1024x1792" | etc.
              quality   "standard" | "hd"
            Example:
              {"messages":[{"role":"user","content":"<prompt>"}],
               "generation_config":{"size":"1792x1024","quality":"hd","n":1}}

            Passthrough (topics: image-to-image, extra_body, extra_headers, endpoint_path) — \
            any field our schema doesn't model is forwarded VERBATIM into the \
            /images/generations JSON body, so you can drive provider-specific params \
            (e.g. Volcengine Seedream image-to-image via an `image` field, `watermark`, \
            `tools`). Two ways, both optional & additive:
              • implicit: any unknown TOP-LEVEL key → request body
              • explicit: `extra_body` (object, merged into body), `extra_headers` \
                (string map, added to request headers), `endpoint_path` (string, \
                overrides "/images/generations" for non-standard endpoints)
            Your keys win over our defaults; `model` is always forced to the resolved id. \
            If you set `response_format`, the b64_json auto-probe is skipped.
            Image-to-image example (Seedream — image goes in the BODY, not messages):
              {"prompt":"make the eyes blue","image":"data:image/png;base64,<...>",
               "size":"2K","watermark":false}
            Explicit-envelope example:
              {"messages":[{"role":"user","content":"<prompt>"}],
               "extra_body":{"image":"<url-or-data-uri>","seed":42},
               "extra_headers":{"X-Custom":"1"},"endpoint_path":"/api/v3/images/generations"}
            """
        case .anthropic, .none:
            return ""
        }
    }

    // MARK: - Internal

    private static func performRun(modelIdOrName: String,
                                    providerFilter: String?,
                                    inputJSON: String,
                                    systemPrompt: String?,
                                    maxTokens: Int,
                                    temperature: Double,
                                    outputHostPath: String?,
                                    streamFd: Int32,
                                    callerSid: String?) async throws -> [String: Any] {
        let entry = try await resolveModelEntry(modelIdOrName, providerFilter: providerFilter)
        let provider = try await LLMProviderFactory.makeProvider(
            for: entry,
            sessionId: OpenCodeChannel.normalizedSessionId(callerSid) ?? OpenCodeChannel.oneOffSessionId())

        let ptSpec = Self.parsePassthroughEnvelope(inputJSON)
        if ptSpec.active {
            guard let openAI = provider as? OpenAIProvider else {
                throw ModelUseError.invalidInput(
                    "passthrough mode is not supported for provider type "
                    + "'\(type(of: provider))' yet — only OpenAI-compatible "
                    + "providers. Use the standard OpenAI input format instead.")
            }
            return try await Self.performRawPassthrough(
                spec: ptSpec, entry: entry, openAI: openAI,
                inputJSON: inputJSON, systemPrompt: systemPrompt,
                maxTokens: maxTokens, outputHostPath: outputHostPath,
                callerSid: callerSid)
        }

        let messages = try parseOpenAIMessages(inputJSON, sessionId: callerSid)
        let generationConfig = Self.parseGenerationConfig(inputJSON)

        var callWarnings: [String] = ptSpec.warnings
        var appliedExtras: [String: Any] = [:]
        if let openAI = provider as? OpenAIProvider {
            if let data = inputJSON.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let extraRaw = parsed["extra_body"] {
                    if let extra = extraRaw as? [String: Any], !extra.isEmpty {
                        openAI.chatExtraBody = extra
                        appliedExtras["extra_body_keys"] = extra.keys.sorted()
                        logger.info("[ModelUseRoute] CHAT-PASSTHROUGH extra_body keys=[\(extra.keys.sorted().joined(separator: ","))]")
                    } else if !(extraRaw is [String: Any]) {
                        callWarnings.append("extra_body is not a JSON object (actual type: \(Self.jsonTypeName(extraRaw))) — ignored. Wrap your fields in an object: \"extra_body\":{...}.")
                    }
                }
                if let hdrsRaw = parsed["extra_headers"] {
                    if let hdrs = hdrsRaw as? [String: Any] {
                        var appliedHeaderKeys: [String] = []
                        for (k, v) in hdrs {
                            if let s = v as? String {
                                openAI.extraHeaders[k] = s
                                appliedHeaderKeys.append(k)
                            } else {
                                callWarnings.append("extra_headers.\(k) value is not a string (actual type: \(Self.jsonTypeName(v))) — this header was ignored. Header values must be JSON strings.")
                            }
                        }
                        if !appliedHeaderKeys.isEmpty {
                            appliedExtras["extra_headers_keys"] = appliedHeaderKeys.sorted()
                        }
                    } else {
                        callWarnings.append("extra_headers is not a JSON object (actual type: \(Self.jsonTypeName(hdrsRaw))) — all custom headers were ignored.")
                    }
                }
            }
            if let customPath = Self.parseCustomEndpointPath(inputJSON) {
                openAI.absoluteEndpointOverride = customPath
                appliedExtras["custom_endpoint"] = customPath
                logger.info("[ModelUseRoute] CUSTOM-ENDPOINT absolute path=\(customPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? customPath)")
            }
        } else if let data = inputJSON.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if parsed["extra_body"] != nil {
                let hint = provider is GeminiProvider
                    ? " For Gemini, use the top-level \"generation_config\" field (snake_case) instead — it is merged into the request's generationConfig."
                    : ""
                callWarnings.append("extra_body is only applied to OpenAI-compatible providers; ignored for \(type(of: provider)).\(hint)")
            }
            if parsed["extra_headers"] != nil {
                callWarnings.append("extra_headers is only applied to OpenAI-compatible providers; ignored for \(type(of: provider)).")
            }
        }

        if let genCfg = generationConfig, let gemini = provider as? GeminiProvider {
            gemini.extraGenerationConfig = genCfg
        }

        let modalities = entry.model.capabilities.supportedModalities
        let outputExt0 = outputHostPath.map { ($0 as NSString).pathExtension.lowercased() } ?? ""

        let hasImageInput = messages.contains { !$0.images.isEmpty }
        if hasImageInput && !modalities.contains(.imageInput) {
            throw ModelUseError.modalityNotSupported(
                model: entry.model.displayName,
                required: "image_input",
                supported: Self.modalityList(modalities)
            )
        }

        let hasAudioInput = messages.contains { !$0.audios.isEmpty }
        if hasAudioInput && !modalities.contains(.audioInput) {
            throw ModelUseError.modalityNotSupported(
                model: entry.model.displayName,
                required: "audio_input",
                supported: Self.modalityList(modalities)
            )
        }
        if hasAudioInput && !(provider is OpenAIProvider) {
            throw ModelUseError.invalidInput(
                "input_audio is only supported for OpenAI-compatible providers "
                + "(chat/completions and responses paths) for now; provider type "
                + "'\(type(of: provider))' would silently drop the audio.")
        }

        if Self.isImageExtension(outputExt0) && !modalities.contains(.imageOutput) {
            throw ModelUseError.modalityNotSupported(
                model: entry.model.displayName,
                required: "image_output",
                supported: Self.modalityList(modalities)
            )
        }
        if Self.isAudioExtension(outputExt0) && !modalities.contains(.audioOutput) {
            throw ModelUseError.modalityNotSupported(
                model: entry.model.displayName,
                required: "audio_output",
                supported: Self.modalityList(modalities)
            )
        }
        if Self.isVideoExtension(outputExt0) && !modalities.contains(.videoOutput) {
            throw ModelUseError.modalityNotSupported(
                model: entry.model.displayName,
                required: "video_output",
                supported: Self.modalityList(modalities)
            )
        }

        var imageEndpointForResult: ImageEndpointMode?
        let wantsImageOutput = modalities.contains(.imageOutput)
        if wantsImageOutput, let openAI = provider as? OpenAIProvider {
            let instance: ProviderInstance? = await MainActor.run {
                ProviderConfigStore.shared.instance(for: entry.providerInstanceId)
            }

            let imgConfig = Self.parseImageGenerationConfig(inputJSON)
            let prompt = imgConfig.prompt
                ?? messages.last(where: { $0.role == .user })?.content ?? ""
            let inputImages = messages.flatMap { $0.images }

            let passthrough = Self.parseImagePassthrough(inputJSON)
            openAI.imageExtraBody = passthrough.body
            openAI.imagePathOverride = passthrough.path
            for (k, v) in passthrough.headers { openAI.extraHeaders[k] = v }
            callWarnings.append(contentsOf: passthrough.warnings)
            if !passthrough.body.isEmpty || passthrough.path != nil || !passthrough.headers.isEmpty {
                logger.info("[ModelUseRoute] PASSTHROUGH bodyKeys=[\(passthrough.body.keys.sorted().joined(separator: ","))] pathOverride=\(passthrough.path ?? "<nil>") extraHeaderKeys=[\(passthrough.headers.keys.sorted().joined(separator: ","))]")
            }

            let modalityList = Self.modalityList(modalities)
            let endpointModeStr = instance?.imageEndpointMode.rawValue ?? "<no-instance>"
            let endpointResolvedStr = instance?.imageEndpointResolved?.rawValue ?? "<nil>"
            let cliEndpointPreview = Self.parseEndpointOverride(inputJSON)?.rawValue ?? "<none>"
            logger.info("[ModelUseRoute] DECISION-INPUTS model=\(entry.model.id) modalities=[\(modalityList.joined(separator: ","))] instance=\(instance?.label ?? "<nil>") instanceCred=\(instance?.credentialType.rawValue ?? "<nil>") image_endpoint_mode=\(endpointModeStr) image_endpoint_resolved=\(endpointResolvedStr) cliEndpointOverride=\(cliEndpointPreview) providerIsOAuth=\(openAI.isOAuth) codexAccountIdPresent=\(openAI.codexAccountId != nil) customBaseURL=\(openAI.customBaseURL ?? "<nil>") forceResponsesAPI=\(openAI.forceResponsesAPI)")

            let isCodexImage = LLMModel.allCodexOAuthImageModelIDs.contains(entry.model.id)
                && openAI.isOAuth
                && openAI.customBaseURL == nil
                && !openAI.forceResponsesAPI
            if isCodexImage {
                let topModel = await Self.resolveCodexTopLevelModel(
                    forInstance: entry.providerInstanceId, inputJSON: inputJSON)
                if imgConfig.size != nil || imgConfig.quality != nil || imgConfig.n != 1 {
                    logger.info("🖼️ codex image_generation ignores size/quality/n (backend is auto-only): size=\(imgConfig.size ?? "nil") quality=\(imgConfig.quality ?? "nil") n=\(imgConfig.n)")
                }
                logger.info("🖼️ image_endpoint=codex_responses model=\(entry.model.id) topLevel=\(topModel ?? "nil") inputImages=\(inputImages.count)")
                logger.info("[ModelUseRoute] route=codex-oauth-image method=POST url=https://chatgpt.com/backend-api/codex/responses model=\(entry.model.id) topLevelModel=\(topModel ?? "<nil>")")
                let response = try await openAI.generateImageViaCodexResponses(
                    prompt: prompt,
                    inputImages: inputImages,
                    topLevelModel: topModel,
                    imageModel: entry.model.id,
                    size: imgConfig.size,
                    quality: imgConfig.quality
                )
                return Self.attachCallFeedback(try Self.buildMediaResult(
                    response: response, entry: entry,
                    outputHostPath: outputHostPath, outputExt: outputExt0,
                    imageEndpointUsed: nil,
                    callerSid: callerSid
                ), warnings: callWarnings, extras: appliedExtras)
            }

            let isPureImageGenerator = modalities.contains(.imageOutput)
                && !modalities.contains(.textOutput)
                && !openAI.isOAuth

            let cliEndpointOverride = Self.parseEndpointOverride(inputJSON)
            let effectiveMode: ImageEndpointMode = {
                if let cli = cliEndpointOverride { return cli }
                if isPureImageGenerator { return .imagesGenerations }
                guard let instance else { return .auto }
                if instance.imageEndpointMode == .auto, let resolved = instance.imageEndpointResolved {
                    return resolved
                }
                return instance.imageEndpointMode
            }()
            logger.info("[ModelUseRoute] EFFECTIVE-MODE model=\(entry.model.id) isPureImageGenerator=\(isPureImageGenerator) (imageOutput=\(modalities.contains(.imageOutput)) textOutput=\(modalities.contains(.textOutput))) cliOverride=\(cliEndpointOverride?.rawValue ?? "<nil>") effectiveMode=\(effectiveMode.rawValue)")

            if effectiveMode == .imagesGenerations {
                logger.info("🖼️ image_endpoint=images_generations (forced/cached) for \(entry.model.id)")
                logger.info("[ModelUseRoute] route=images-api method=POST url=\(openAI.customBaseURL ?? "https://api.openai.com")/v1/images/\(inputImages.isEmpty ? "generations" : "edits") model=\(entry.model.id) inputImages=\(inputImages.count)")
                let response: LLMResponse
                if inputImages.isEmpty {
                    response = try await openAI.generateImage(
                        prompt: prompt, n: imgConfig.n,
                        size: imgConfig.size, quality: imgConfig.quality
                    )
                } else {
                    response = try await openAI.editImage(
                        prompt: prompt, images: inputImages, n: imgConfig.n,
                        size: imgConfig.size, quality: imgConfig.quality
                    )
                }
                return Self.attachCallFeedback(try Self.buildMediaResult(
                    response: response, entry: entry,
                    outputHostPath: outputHostPath, outputExt: outputExt0,
                    imageEndpointUsed: .imagesGenerations,
                    callerSid: callerSid
                ), warnings: callWarnings, extras: appliedExtras)
            }

            if effectiveMode == .auto, let instance {
                logger.info("🖼️ image_endpoint=auto, probing /v1/images/generations for \(entry.model.id)")
                logger.info("[ModelUseRoute] route=images-api-auto-probe method=POST url=\(openAI.customBaseURL ?? "https://api.openai.com")/v1/images/\(inputImages.isEmpty ? "generations" : "edits") model=\(entry.model.id) inputImages=\(inputImages.count)")
                do {
                    let response: LLMResponse
                    if inputImages.isEmpty {
                        response = try await openAI.generateImage(
                            prompt: prompt, n: imgConfig.n,
                            size: imgConfig.size, quality: imgConfig.quality
                        )
                    } else {
                        response = try await openAI.editImage(
                            prompt: prompt, images: inputImages, n: imgConfig.n,
                            size: imgConfig.size, quality: imgConfig.quality
                        )
                    }
                    await MainActor.run {
                        ProviderConfigStore.shared.setImageEndpointResolved(
                            instanceId: instance.id, endpoint: .imagesGenerations)
                    }
                    return try Self.buildMediaResult(
                        response: response, entry: entry,
                        outputHostPath: outputHostPath, outputExt: outputExt0,
                        imageEndpointUsed: .imagesGenerations,
                        callerSid: callerSid
                    )
                } catch let LLMError.providerError(message) where Self.looksLikeEndpointMissing(message) {
                    logger.info("🖼️ /images/generations rejected (\(message.prefix(120))) — falling back to /chat/completions")
                    await MainActor.run {
                        ProviderConfigStore.shared.setImageEndpointResolved(
                            instanceId: instance.id, endpoint: .chatCompletions)
                    }
                } catch let LLMError.invalidAPIKey(detail) where Self.looksLikeEndpointMissing(detail) {
                    logger.info("🖼️ /images/generations rejected as 401-with-route-error — falling back to /chat/completions")
                    await MainActor.run {
                        ProviderConfigStore.shared.setImageEndpointResolved(
                            instanceId: instance.id, endpoint: .chatCompletions)
                    }
                }
            }

            logger.info("🖼️ image_endpoint=chat_completions for \(entry.model.id) — using standard chat path")
            logger.info("[ModelUseRoute] route=chat-completions-for-image-output method=POST url=\(openAI.customBaseURL ?? "https://api.openai.com")/v1/chat/completions model=\(entry.model.id) — falls through to streamMessage path (THIS IS WHERE Missing scopes:api.model.images.request COMES FROM if it fires for a pure image generator)")
            imageEndpointForResult = .chatCompletions
        }

        if let openAI = provider as? OpenAIProvider {
            logger.info("[ModelUseRoute] route=standard-streamMessage method=POST url=\(openAI.customBaseURL ?? "https://api.openai.com")/v1/chat/completions model=\(entry.model.id) wantsImageOutput=\(modalities.contains(.imageOutput)) isStreaming=\(streamFd >= 0)")
        } else {
            logger.info("[ModelUseRoute] route=standard-streamMessage providerKind=\(type(of: provider)) model=\(entry.model.id) wantsImageOutput=\(modalities.contains(.imageOutput))")
        }
        let isStreaming = streamFd >= 0

        if isStreaming {
            var fullText = ""
            var emittedOutput = false
            try await withTransientRetry(label: "run/stream \(entry.model.id)",
                                         canRetry: { !emittedOutput }) {
                fullText = ""
                let stream = try await provider.streamMessage(
                    messages: messages,
                    systemPrompt: systemPrompt,
                    maxTokens: maxTokens,
                    temperature: temperature >= 0 ? temperature : nil
                )
                for try await chunk in stream {
                    switch chunk {
                    case .text(let t):
                        fullText += t
                        emittedOutput = true
                        let data = Data(t.utf8)
                        data.withUnsafeBytes { buf in
                            _ = write(streamFd, buf.baseAddress!, buf.count)
                        }
                    case .finished:
                        _ = write(streamFd, "\n", 1)
                    default:
                        break
                    }
                }
            }

            if let outputHostPath {
                try writeOutputFile(text: fullText, path: outputHostPath)
            }

            return Self.attachCallFeedback([
                "model_id": entry.model.id,
                "model_name": entry.model.displayName,
                "output_text": fullText,
                "streamed": true,
                "output_file": outputHostPath.map { Self.toLinuxPath($0) } ?? NSNull(),
            ], warnings: callWarnings, extras: appliedExtras)
        } else {
            let response = try await withTransientRetry(label: "run/send \(entry.model.id)") {
                try await provider.sendMessage(
                    messages: messages,
                    systemPrompt: systemPrompt,
                    maxTokens: maxTokens,
                    temperature: temperature >= 0 ? temperature : nil
                )
            }

            let outputExt = outputHostPath.map { ($0 as NSString).pathExtension.lowercased() } ?? ""
            let outputIsStructured = ["json", "yaml", "yml"].contains(outputExt)
            let outputIsMedia = Self.isMediaExtension(outputExt)

            var mediaFiles: [[String: Any]] = []
            let callerSid = callerSid ?? ""
            let attachDir: String
            if !callerSid.isEmpty {
                attachDir = AIChatViewModel.psycheAttachmentsPersistentDir(for: callerSid).path
            } else {
                attachDir = RootfsManager.shared.dataPath
                    .appendingPathComponent("var/psyche/attachments").path
            }
            let modelSlug = entry.model.id.replacingOccurrences(of: "/", with: "_")
            let sessionShort = callerSid
                .replacingOccurrences(of: "-", with: "")
                .prefix(8)
            let sessionTag = sessionShort.isEmpty ? "" : "\(sessionShort)-"
            let ts = Int(Date().timeIntervalSince1970)

            for (idx, attachment) in response.mediaAttachments.enumerated() {
                let nativeExt = Self.fileExtension(for: attachment.mimeType)

                let filePath: String
                if idx == 0, let outputHostPath, response.text.isEmpty, outputIsMedia {
                    let dir = (outputHostPath as NSString).deletingLastPathComponent
                    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                    filePath = outputHostPath
                } else if let outputHostPath, !outputIsStructured {
                    let dir = (outputHostPath as NSString).deletingLastPathComponent
                    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                    filePath = (dir as NSString).appendingPathComponent("model-use-\(sessionTag)\(modelSlug)-\(ts)-\(idx).\(nativeExt)")
                } else {
                    try? FileManager.default.createDirectory(atPath: attachDir, withIntermediateDirectories: true)
                    filePath = (attachDir as NSString).appendingPathComponent("model-use-\(sessionTag)\(modelSlug)-\(ts)-\(idx).\(nativeExt)")
                }

                let targetExt = (filePath as NSString).pathExtension.lowercased()
                let outputData = Self.convertMediaIfNeeded(
                    data: attachment.data,
                    sourceMime: attachment.mimeType,
                    targetExtension: targetExt
                )

                try outputData.write(to: URL(fileURLWithPath: filePath))
                let linuxPath = Self.guestLogicalPath(forSavedFile: filePath, callerSid: callerSid)
                mediaFiles.append([
                    "type": attachment.type.rawValue,
                    "mime_type": Self.mimeType(for: targetExt) ?? attachment.mimeType,
                    "path": linuxPath,
                    "size": outputData.count,
                ])
                logger.info("Saved \(attachment.type.rawValue) attachment (\(outputData.count) bytes) → \(filePath)")
            }

            if let outputHostPath {
                if outputIsStructured {
                    try writeStructuredOutput(
                        text: response.text, mediaFiles: mediaFiles,
                        model: entry.model, usage: response.usage,
                        path: outputHostPath, format: outputExt
                    )
                } else if !outputIsMedia || mediaFiles.isEmpty {
                    if !response.text.isEmpty {
                        try writeOutputFile(text: response.text, path: outputHostPath)
                    }
                }
            }

            var result: [String: Any] = [
                "model_id": entry.model.id,
                "model_name": entry.model.displayName,
                "output_text": response.text,
                "stop_reason": response.stopReason ?? "end_turn",
                "streamed": false,
                "output_file": outputHostPath.map { Self.toLinuxPath($0) } ?? NSNull(),
            ]
            if !mediaFiles.isEmpty {
                result["media_files"] = mediaFiles
            }
            if let usage = response.usage {
                result["usage"] = [
                    "input_tokens": usage.inputTokens,
                    "output_tokens": usage.outputTokens,
                ]
            }
            if let imageEndpointForResult {
                result["image_endpoint"] = imageEndpointForResult.rawValue
            }
            return Self.attachCallFeedback(result, warnings: callWarnings, extras: appliedExtras)
        }
    }

    // MARK: - Model Resolution

    @MainActor
    private static func resolveModelEntry(_ idOrName: String, providerFilter: String? = nil) throws -> ModelEntry {
        let store = ProviderConfigStore.shared
        let q = idOrName.lowercased()

        var agentEntries = store.resolvedAgentLoopEntries
            .filter { store.instance(for: $0.providerInstanceId)?.isEnabled == true }

        if let providerFilter, !providerFilter.isEmpty {
            let pf = providerFilter.lowercased()
            let filtered = agentEntries.filter { entry in
                guard let inst = store.instance(for: entry.providerInstanceId) else { return false }
                return inst.label.lowercased() == pf || inst.id.lowercased() == pf
            }
            if filtered.isEmpty {
                throw ModelUseError.modelNotFound("No provider matches --provider '\(providerFilter)'. Use 'psyche-model-use list' to see provider labels.")
            }
            agentEntries = filtered
        }

        if let slashIdx = idOrName.firstIndex(of: "/") {
            let labelPart = idOrName[..<slashIdx].lowercased()
            let modelPart = idOrName[idOrName.index(after: slashIdx)...].lowercased()
            if !labelPart.isEmpty && !modelPart.isEmpty {
                if let entry = agentEntries.first(where: { entry in
                    guard let inst = store.instance(for: entry.providerInstanceId) else { return false }
                    return inst.label.lowercased() == labelPart
                        && entry.model.id.lowercased() == modelPart
                }) {
                    return entry
                }
            }
        }

        if let entry = agentEntries.first(where: { $0.model.id.lowercased() == q }) {
            return entry
        }

        if let entry = agentEntries.first(where: { $0.model.displayName.lowercased() == q }) {
            return entry
        }

        if let entry = agentEntries.first(where: { $0.model.id.lowercased().hasPrefix(q) }) {
            return entry
        }

        if let entry = agentEntries.first(where: { $0.model.displayName.lowercased().contains(q) }) {
            return entry
        }

        let allAgentEntryIds = Set(agentEntries.map(\.id))
        if allAgentEntryIds.contains(idOrName),
           let entry = store.entry(for: idOrName),
           store.instance(for: entry.providerInstanceId)?.isEnabled == true {
            return entry
        }

        if agentEntries.isEmpty {
            throw ModelUseError.modelNotFound("\(idOrName) — \(Self.noModelsHint)")
        }
        throw ModelUseError.modelNotFound(idOrName)
    }

    // MARK: - OpenAI Message Parsing

    private static func parseOpenAIMessages(_ json: String, sessionId: String?) throws -> [LLMMessage] {
        guard let data = json.data(using: .utf8) else {
            throw ModelUseError.invalidInput("Failed to decode input as UTF-8")
        }

        let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let parsed else {
            throw ModelUseError.invalidInput("Input must be a JSON object with a 'messages' array")
        }

        guard let rawMessages = parsed["messages"] as? [[String: Any]] else {
            if let topPrompt = parsed["prompt"] as? String, !topPrompt.isEmpty {
                return [LLMMessage(role: .user, content: topPrompt)]
            }
            throw ModelUseError.invalidInput("Missing 'messages' array in input JSON. For image generation, pass a top-level \"prompt\" (e.g. {\"prompt\":\"...\",\"size\":\"1024x1024\"}); for chat, pass a \"messages\" array.")
        }

        var messages: [LLMMessage] = []
        for msg in rawMessages {
            guard let roleStr = msg["role"] as? String else { continue }

            if roleStr == "tool" || roleStr == "function" { continue }

            let role: LLMMessage.Role
            switch roleStr {
            case "user": role = .user
            case "assistant": role = .assistant
            case "system": continue // system handled separately via --system
            default: continue
            }

            var content = ""
            var images: [LLMMessage.ImageAttachment] = []
            var audios: [LLMMessage.AudioAttachment] = []

            if let text = msg["content"] as? String {
                content = text
            } else if let parts = msg["content"] as? [[String: Any]] {
                for part in parts {
                    let partType = part["type"] as? String ?? ""
                    if partType == "text", let t = part["text"] as? String {
                        if !content.isEmpty { content += "\n" }
                        content += t
                    } else if partType == "image_url",
                              let imgObj = part["image_url"] as? [String: Any],
                              let url = imgObj["url"] as? String {
                        let img = try Self.resolveImageURL(url, sessionId: sessionId)
                        images.append(img)
                    } else if partType == "input_audio" {
                        guard let audioObj = part["input_audio"] as? [String: Any],
                              let b64 = audioObj["data"] as? String, !b64.isEmpty else {
                            throw ModelUseError.invalidInput(
                                "input_audio block is malformed. Expected {\"type\":\"input_audio\",\"input_audio\":{\"data\":\"<base64>\",\"format\":\"wav\"}}.")
                        }
                        guard Data(base64Encoded: b64, options: [.ignoreUnknownCharacters]) != nil else {
                            throw ModelUseError.invalidInput(
                                "input_audio.data is not valid base64.")
                        }
                        let format = (audioObj["format"] as? String)?.lowercased() ?? "wav"
                        audios.append(LLMMessage.AudioAttachment(format: format, base64Data: b64))
                    }
                }
            } else {
                continue
            }

            guard !content.isEmpty || !images.isEmpty || !audios.isEmpty else { continue }
            var message = LLMMessage(role: role, content: content)
            message.images = images
            message.audios = audios
            messages.append(message)
        }

        guard !messages.isEmpty else {
            throw ModelUseError.invalidInput("No valid user/assistant messages found in input")
        }

        return messages
    }

    // MARK: - Generation Config Passthrough

    /// Parse optional `generation_config` from the input JSON.
    private static func parseGenerationConfig(_ json: String) -> [String: Any]? {
        guard let data = json.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let config = parsed["generation_config"] as? [String: Any],
              !config.isEmpty else {
            return nil
        }

        let imageConfigKeys: Set<String> = [
            "aspect_ratio", "aspectRatio",
            "image_size", "imageSize",
            "number_of_images", "numberOfImages",
            "person_generation", "personGeneration",
        ]

        var imageConfig: [String: Any] = [:]
        var topLevel: [String: Any] = [:]

        for (key, value) in config {
            if imageConfigKeys.contains(key) {
                let mapped: String
                switch key {
                case "aspect_ratio": mapped = "aspectRatio"
                case "image_size": mapped = "imageSize"
                case "number_of_images": mapped = "numberOfImages"
                case "person_generation": mapped = "personGeneration"
                default: mapped = key
                }
                imageConfig[mapped] = value
            } else {
                topLevel[key] = value
            }
        }

        if !imageConfig.isEmpty {
            topLevel["imageConfig"] = imageConfig
        }

        return topLevel.isEmpty ? nil : topLevel
    }

    // MARK: - Image Generation Config (for /images/generations)

    private struct ImageGenConfig {
        var prompt: String?
        var n: Int = 1
        var size: String?
        var quality: String?
    }

    /// Parse image generation parameters for the /images/generations endpoint.
    private static func parseImageGenerationConfig(_ json: String) -> ImageGenConfig {
        var config = ImageGenConfig()
        guard let data = json.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return config
        }

        if let genCfg = parsed["generation_config"] as? [String: Any] {
            if let n = genCfg["n"] as? Int ?? genCfg["number_of_images"] as? Int {
                config.n = max(1, n)
            }
            if let size = genCfg["size"] as? String ?? genCfg["image_size"] as? String {
                config.size = size
            }
            if let quality = genCfg["quality"] as? String {
                config.quality = quality
            }
        }

        if let prompt = parsed["prompt"] as? String, !prompt.isEmpty {
            config.prompt = prompt
        }
        if let n = parsed["n"] as? Int {
            config.n = max(1, n)
        }
        if let size = parsed["size"] as? String {
            config.size = size
        }
        if let quality = parsed["quality"] as? String {
            config.quality = quality
        }
        return config
    }

    /// verbatim to the /images/generations request.
    private struct ImagePassthrough {
        var body: [String: Any] = [:]
        var headers: [String: String] = [:]
        var path: String? = nil
        /// Type-mismatch feedback.
        var warnings: [String] = []
    }

    /// Keys the bridge already interprets itself - never treated as implicit passthrough body fields, so
    /// existing callers' structure/behavior is unchanged.
    private static let imageReservedKeys: Set<String> = [
        "messages", "model", "chat_model", "prompt", "n", "number_of_images",
        "size", "image_size", "quality", "generation_config", "endpoint",
        "image_endpoint", "endpoint_path", "extra_body", "extra_headers",
        "stream", "temperature", "max_tokens",
    ]

    /// Parse passthrough extras from the input JSON.
    private static func parseImagePassthrough(_ json: String) -> ImagePassthrough {
        var result = ImagePassthrough()
        guard let data = json.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return result }

        for (k, v) in parsed where !imageReservedKeys.contains(k) {
            result.body[k] = v
        }
        if let extraRaw = parsed["extra_body"] {
            if let extra = extraRaw as? [String: Any] {
                for (k, v) in extra { result.body[k] = v }
            } else {
                result.warnings.append("extra_body is not a JSON object (actual type: \(Self.jsonTypeName(extraRaw))) — ignored. Wrap your fields in an object: \"extra_body\":{...}.")
            }
        }
        if let hdrsRaw = parsed["extra_headers"] {
            if let hdrs = hdrsRaw as? [String: Any] {
                for (k, v) in hdrs {
                    if let s = v as? String {
                        result.headers[k] = s
                    } else {
                        result.warnings.append("extra_headers.\(k) value is not a string (actual type: \(Self.jsonTypeName(v))) — this header was ignored. Header values must be JSON strings.")
                    }
                }
            } else {
                result.warnings.append("extra_headers is not a JSON object (actual type: \(Self.jsonTypeName(hdrsRaw))) — all custom headers were ignored.")
            }
        }
        if let p = (parsed["endpoint_path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !p.isEmpty {
            result.path = p
        }
        return result
    }

    // MARK: - Call Feedback [T-model-use-passthrough-warnings]

    /// Append the collected `warnings` and `applied_extras` to a result dict.
    private static func attachCallFeedback(
        _ result: [String: Any],
        warnings: [String],
        extras: [String: Any]
    ) -> [String: Any] {
        var r = result
        if !warnings.isEmpty {
            var merged = r["warnings"] as? [String] ?? []
            var seen = Set(merged)
            for w in warnings where !seen.contains(w) {
                merged.append(w); seen.insert(w)
            }
            r["warnings"] = merged
        }
        if !extras.isEmpty, r["applied_extras"] == nil {
            r["applied_extras"] = extras
        }
        return r
    }

    // MARK: - Passthrough Mode [T-model-use-passthrough-mode]

    /// Explicit passthrough envelope: verbatim body/headers/endpoint, raw (unparsed) response output.
    private struct PassthroughSpec {
        var endpoint: String? = nil
        var method: String = "POST"
        var headers: [String: String] = [:]
        var body: [String: Any] = [:]
        var bodyMode: String = "merge"
        var active: Bool = false
        /// Fields the caller provided but the implementation ignored/downgraded - surfaced in the result's
        /// `warnings` array so an AI caller can self-correct on the next attempt.
        var warnings: [String] = []
    }

    /// Human-readable JSON type name for warning messages.
    private static func jsonTypeName(_ v: Any) -> String {
        switch v {
        case is String: return "string"
        case is NSNumber: return (v as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() ? "bool" : "number" } ?? "number"
        case is [Any]: return "array"
        case is [String: Any]: return "object"
        case is NSNull: return "null"
        default: return "\(type(of: v))"
        }
    }

    private static func parsePassthroughEnvelope(_ json: String) -> PassthroughSpec {
        var spec = PassthroughSpec()
        guard let data = json.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return spec }

        guard let env = parsed["passthrough"] as? [String: Any] else {
            if let wrongType = parsed["passthrough"] {
                spec.warnings.append("Top-level 'passthrough' is not a JSON object (actual type: \(Self.jsonTypeName(wrongType))) — it was ignored and this call ran in STANDARD mode. Expected shape: {\"passthrough\":{\"endpoint\":...,\"body\":{...}}}.")
                return spec
            }
            let envelopeKeys: Set<String> = ["endpoint", "body", "body_mode", "headers", "method"]
            for (k, v) in parsed where !imageReservedKeys.contains(k) {
                guard let obj = v as? [String: Any] else { continue }
                let normalized = k.lowercased()
                    .replacingOccurrences(of: "_", with: "")
                    .replacingOccurrences(of: "-", with: "")
                let looksLikeName = normalized == "passthrough" || normalized == "passthru"
                    || normalized == "passthough" || normalized == "pathrough"
                let looksLikeShape = !Set(obj.keys).isDisjoint(with: envelopeKeys)
                if looksLikeName || looksLikeShape {
                    spec.warnings.append("Top-level key '\(k)' looks like a passthrough envelope, but the exact key must be lowercase 'passthrough' — it was ignored and this call ran in STANDARD mode.")
                }
            }
            return spec
        }
        spec.active = true

        if let epRaw = env["endpoint"] {
            if let ep = (epRaw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !ep.isEmpty {
                spec.endpoint = ep
            } else {
                spec.warnings.append("passthrough.endpoint is not a non-empty string (actual type: \(Self.jsonTypeName(epRaw))) — ignored; the default chat/completions path was used.")
            }
        }
        if let mRaw = env["method"] {
            let allowed = ["GET", "POST", "PUT", "DELETE", "PATCH"]
            if let m = (mRaw as? String)?.uppercased(), allowed.contains(m) {
                spec.method = m
            } else {
                let desc = (mRaw as? String) ?? Self.jsonTypeName(mRaw)
                spec.warnings.append("method value '\(desc)' is not supported (supported: GET/POST/PUT/DELETE/PATCH) — sent as POST.")
            }
        }
        if let hRaw = env["headers"] {
            if let hdrs = hRaw as? [String: Any] {
                for (k, v) in hdrs {
                    if let s = v as? String {
                        spec.headers[k] = s
                    } else {
                        spec.warnings.append("passthrough.headers.\(k) value is not a string (actual type: \(Self.jsonTypeName(v))) — this header was ignored. Header values must be JSON strings.")
                    }
                }
            } else {
                spec.warnings.append("passthrough.headers is not a JSON object (actual type: \(Self.jsonTypeName(hRaw))) — all custom headers were ignored.")
            }
        }
        if let bRaw = env["body"] {
            if let b = bRaw as? [String: Any] {
                spec.body = b
            } else {
                spec.warnings.append("passthrough.body is not a JSON object (actual type: \(Self.jsonTypeName(bRaw))) — ignored. Wrap your body fields in an object: \"body\":{...}.")
            }
        }
        if let bmRaw = env["body_mode"] {
            if let bm = (bmRaw as? String)?.lowercased(), ["merge", "replace"].contains(bm) {
                spec.bodyMode = bm
            } else {
                let desc = (bmRaw as? String) ?? Self.jsonTypeName(bmRaw)
                spec.warnings.append("body_mode value '\(desc)' is invalid (only merge/replace are supported) — treated as merge.")
            }
        }
        return spec
    }

    /// Parse a CUSTOM endpoint address from `--endpoint` / top-level `endpoint` / `image_endpoint` values.
    private static func parseCustomEndpointPath(_ json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = (parsed["image_endpoint"] as? String)
                  ?? (parsed["endpoint"] as? String)
        else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("/") ? Self.toLinuxPath(trimmed) : nil
    }

    /// Execute a raw passthrough request and build the metadata result.
    private static func performRawPassthrough(
        spec: PassthroughSpec,
        entry: ModelEntry,
        openAI: OpenAIProvider,
        inputJSON: String,
        systemPrompt: String?,
        maxTokens: Int,
        outputHostPath: String?,
        callerSid: String?
    ) async throws -> [String: Any] {
        var warnings = spec.warnings
        var bodyObject: [String: Any]?
        if spec.bodyMode == "replace" {
            bodyObject = spec.body.isEmpty ? nil : spec.body
            if spec.body.isEmpty {
                warnings.append("body_mode=replace but body is empty or missing — this request was sent with NO body. If that is not what you intended, check that your fields are nested inside passthrough.body (not at the top level).")
            }
        } else {
            var baseline: [String: Any] = ["model": entry.model.id]
            if let msgs = try? parseOpenAIMessages(inputJSON, sessionId: callerSid), !msgs.isEmpty {
                var arr: [[String: Any]] = []
                if let sys = systemPrompt, !sys.isEmpty {
                    arr.append(["role": "system", "content": sys])
                }
                for m in msgs {
                    arr.append(["role": m.role == .user ? "user" : "assistant", "content": m.content])
                }
                baseline["messages"] = arr
                baseline["max_tokens"] = maxTokens
                baseline["stream"] = false
            }
            for (k, v) in spec.body { baseline[k] = v }
            baseline["model"] = entry.model.id
            bodyObject = baseline
        }

        let result = try await openAI.rawPassthroughRequest(
            endpoint: spec.endpoint,
            method: spec.method,
            headers: spec.headers,
            bodyObject: bodyObject
        )

        var out: [String: Any] = [
            "passthrough": true,
            "http_status": result.status,
            "content_type": result.contentType ?? NSNull(),
            "bytes": result.data.count,
            "endpoint_url": result.url,
            "body_mode": spec.bodyMode,
            "model_id": entry.model.id,
        ]
        if let outputHostPath {
            let dir = (outputHostPath as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            do {
                try result.data.write(to: URL(fileURLWithPath: outputHostPath))
                out["output_file"] = Self.toLinuxPath(outputHostPath)
            } catch {
                out["output_error"] = "Could not write --output at \(Self.toLinuxPath(outputHostPath)): \(error.localizedDescription)"
                if let text = String(data: result.data, encoding: .utf8) {
                    out["response_text"] = text.count > 65536 ? String(text.prefix(65536)) + "…[truncated]" : text
                }
            }
        } else if let text = String(data: result.data, encoding: .utf8) {
            let capped = text.count > 65536 ? String(text.prefix(65536)) + "…[truncated]" : text
            out["response_text"] = capped
            if text.count > 65536 { out["truncated"] = true }
        } else {
            out["hint"] = "Response is binary (\(result.data.count) bytes) and no --output was given — re-run with --output <path> to save it."
        }
        if result.status < 200 || result.status >= 300 {
            out["error_hint"] = "Provider returned HTTP \(result.status); the raw response body above/in the output file is unmodified."
        }
        if !warnings.isEmpty {
            out["warnings"] = warnings
        }
        let logURL = result.url.split(separator: "?", maxSplits: 1).first.map(String.init) ?? result.url
        logger.info("[ModelUseRoute] raw-passthrough done status=\(result.status) bytes=\(result.data.count) url=\(logURL) warnings=\(warnings.count)")
        return out
    }

    /// Parse the optional `image_endpoint` override from the input JSON.
    private static func parseEndpointOverride(_ json: String) -> ImageEndpointMode? {
        guard let data = json.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = (parsed["image_endpoint"] as? String)
                  ?? (parsed["endpoint"] as? String)
                  ?? ((parsed["generation_config"] as? [String: Any])?["image_endpoint"] as? String)
        else { return nil }
        switch raw.lowercased() {
        case "auto": return .auto
        case "images_generations", "images-generations", "images-gen": return .imagesGenerations
        case "chat_completions", "chat-completions", "chat": return .chatCompletions
        default: return nil
        }
    }

    /// Resolve the Codex text model that drives the image_generation tool. The
    /// codex /responses body needs a `model` (it triggers the tool; it does not
    /// affect image quality). Pick the highest-version `gpt-`-prefixed model
    /// configured on the instance, so the freshest available Codex model is used
    /// without hardcoding a version that may age out.
    ///
    /// Precedence:
    ///   1. Explicit override — `generation_config.model` / top-level `chat_model`.
    ///   2. Highest-version `gpt-*` (non-image) model on the instance.
    ///   3. Fallback "gpt-5.5".
    @MainActor
    private static func resolveCodexTopLevelModel(forInstance instanceId: String,
                                                  inputJSON: String) -> String? {
        if let data = inputJSON.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let explicit = (parsed["chat_model"] as? String)
                ?? ((parsed["generation_config"] as? [String: Any])?["model"] as? String)
            if let explicit, !explicit.isEmpty { return explicit }
        }

        let models = ProviderConfigStore.shared.entries(for: instanceId).map(\.model)
        let candidates = models.filter {
            $0.id.hasPrefix("gpt-")
                && !$0.capabilities.supportedModalities.contains(.imageOutput)
        }
        if let latest = candidates.max(by: {
            gptVersionTuple($0.id).lexicographicallyPrecedes(gptVersionTuple($1.id))
        }) {
            return latest.id
        }
        return "gpt-5.5"
    }

    /// Extract the first dotted-number run from a `gpt-` model id as a comparable tuple, e.g. "gpt-5.5" →
    /// [5,5], "gpt-5.3-codex" → [5,3], "gpt-5" → [5].
    private static func gptVersionTuple(_ id: String) -> [Int] {
        let afterDigit = id.drop { !$0.isNumber }
        let run = afterDigit.prefix { $0.isNumber || $0 == "." }
        return run.split(separator: ".").compactMap { Int($0) }
    }

    /// Heuristic: does this provider error indicate the route does not exist on this base URL?
    private static func looksLikeEndpointMissing(_ message: String) -> Bool {
        let m = message.lowercased()
        return m.contains("404")
            || m.contains("not found")
            || m.contains("no such endpoint")
            || m.contains("unknown endpoint")
            || m.contains("invalid url")
            || m.contains("method not allowed")
            || m.contains("unsupported route")
            || m.contains("405")
    }
}
