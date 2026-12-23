//
//  ModelProtocolFilterChecks.swift
//  PsycheTests - standalone protocol-aware /models filtering regression checks
//
//  Compiles & runs with:
//    xcrun swiftc -parse-as-library src/ios/PsycheTests/Standalone/ModelProtocolFilterChecks.swift \
//      -o "$RUNNER_TEMP/psyche-model-protocol-checks"
//    "$RUNNER_TEMP/psyche-model-protocol-checks"
//

import Foundation

@main
enum ModelProtocolFilterChecks {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func readRepoFile(_ relativePath: String) -> String {
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(relativePath)
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            expect(false, "Could not read \(relativePath)")
            return ""
        }
        return text
    }

    static func between(_ source: String, _ start: String, _ end: String) -> String? {
        guard let r0 = source.range(of: start),
              let r1 = source.range(of: end, range: r0.upperBound..<source.endIndex) else {
            return nil
        }
        return String(source[r0.upperBound..<r1.lowerBound])
    }

    static func run(_ executable: String, _ arguments: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    static func main() {
        let apiSrc = readRepoFile("src/ios/Providers/OpenAI/OpenAIModelsAPI.swift")
        let storeSrc = ["ProviderConfig.swift","ProviderConfigStore.swift","ProviderConfigStore+Instances.swift","ProviderConfigStore+Entries.swift","ProviderConfigStore+Selections.swift","ProviderConfigStore+BulkUpdate.swift","ProviderConfigStore+ShadowVoice.swift","ProviderConfigStore+ModelRefresh.swift","ProviderConfigStore+ThinkingRules.swift","ModelRefreshSupport.swift","ProviderKeychainHelper.swift"].map { readRepoFile("src/ios/Providers/" + $0) }.joined(separator: "\n")

        guard let parsingBlock = between(apiSrc, "// BEGIN ModelListParsing", "// END ModelListParsing") else {
            expect(false, "Missing // BEGIN ModelListParsing ... // END ModelListParsing in OpenAIModelsAPI.swift")
            exit(1)
        }

        let harness = """
        import Foundation
        import CoreFoundation
        \(parsingBlock)

        var harnessFailures = 0
        func check(_ ok: Bool, _ label: String) {
            if !ok {
                harnessFailures += 1
                print("HARNESS FAIL: \\(label)")
            }
        }

        func parseEntry(_ json: String) -> [String: Any] {
            let data = Data(json.utf8)
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            return obj ?? [:]
        }

        let chatOnly = parseEntry(#"{"id":"qwen-coder","protocol":"chat-completions"}"#)
        check(ModelListParsing.isCompatible(entry: chatOnly, with: .chatCompletions),
              "OpenCode chat-completions accepted by .chatCompletions")
        check(!ModelListParsing.isCompatible(entry: chatOnly, with: .responses),
              "OpenCode chat-completions rejected by .responses")

        let responsesOnly = parseEntry(#"{"id":"gpt-5-codex","protocol":"responses"}"#)
        check(ModelListParsing.isCompatible(entry: responsesOnly, with: .responses),
              "OpenCode responses accepted by .responses")
        check(!ModelListParsing.isCompatible(entry: responsesOnly, with: .chatCompletions),
              "OpenCode responses rejected by .chatCompletions")

        let messagesOnly = parseEntry(#"{"id":"claude-sonnet","protocol":"messages"}"#)
        check(!ModelListParsing.isCompatible(entry: messagesOnly, with: .chatCompletions),
              "OpenCode messages rejected by .chatCompletions")
        check(!ModelListParsing.isCompatible(entry: messagesOnly, with: .responses),
              "OpenCode messages rejected by .responses")
        check(ModelListParsing.isCompatible(entry: messagesOnly, with: .messages),
              "OpenCode messages accepted by .messages")

        let geminiOnly = parseEntry(#"{"id":"gemini-2.5-pro","protocol":"generate-content"}"#)
        check(!ModelListParsing.isCompatible(entry: geminiOnly, with: .chatCompletions),
              "OpenCode generate-content rejected by .chatCompletions")
        check(!ModelListParsing.isCompatible(entry: geminiOnly, with: .responses),
              "OpenCode generate-content rejected by .responses")
        check(ModelListParsing.isCompatible(entry: geminiOnly, with: .generateContent),
              "OpenCode generate-content accepted by .generateContent")

        let multiProtocol = parseEntry(#"{"id":"gpt-5","protocols":["chat-completions","responses"]}"#)
        check(ModelListParsing.isCompatible(entry: multiProtocol, with: .chatCompletions),
              "Multi-protocol accepted by .chatCompletions")
        check(ModelListParsing.isCompatible(entry: multiProtocol, with: .responses),
              "Multi-protocol accepted by .responses")

        let endpointPaths = parseEntry(#"{"id":"llama-3.3","endpoints":["/v1/chat/completions"]}"#)
        check(ModelListParsing.isCompatible(entry: endpointPaths, with: .chatCompletions),
              "Endpoint /v1/chat/completions accepted by .chatCompletions")
        check(!ModelListParsing.isCompatible(entry: endpointPaths, with: .responses),
              "Endpoint /v1/chat/completions rejected by .responses")

        let unannotated = parseEntry(#"{"id":"deepseek-chat"}"#)
        check(ModelListParsing.isCompatible(entry: unannotated, with: .chatCompletions),
              "Unannotated entry accepted by .chatCompletions")
        check(ModelListParsing.isCompatible(entry: unannotated, with: .responses),
              "Unannotated entry accepted by .responses")
        check(ModelListParsing.isCompatible(entry: unannotated, with: .messages),
              "Unannotated entry accepted by .messages")
        check(ModelListParsing.isCompatible(entry: unannotated, with: .generateContent),
              "Unannotated entry accepted by .generateContent")

        let unknownProto = parseEntry(#"{"id":"custom-1","protocol":"proprietary-v2"}"#)
        check(ModelListParsing.isCompatible(entry: unknownProto, with: .chatCompletions),
              "Unknown protocol accepted by .chatCompletions")
        check(ModelListParsing.isCompatible(entry: unknownProto, with: .responses),
              "Unknown protocol accepted by .responses")
        check(ModelListParsing.supportedProtocols(of: unknownProto) == nil,
              "Unknown protocol returns nil supportedProtocols")

        let nestedApi = parseEntry(#"{"id":"gpt-5.1","api":{"protocol":"openai_responses"}}"#)
        check(ModelListParsing.isCompatible(entry: nestedApi, with: .responses),
              "Nested api.protocol openai_responses normalized and accepted by .responses")
        check(!ModelListParsing.isCompatible(entry: nestedApi, with: .chatCompletions),
              "Nested api.protocol openai_responses rejected by .chatCompletions")

        check(ModelListParsing.isCompatible(entry: messagesOnly, with: nil),
              "nil expectedProtocol accepts any entry")

        if harnessFailures > 0 {
            exit(1)
        }
        print("ModelListParsing runtime checks passed.")
        """

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("psyche-model-proto-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let harnessURL = tempDir.appendingPathComponent("harness.swift")
        let binURL = tempDir.appendingPathComponent("harness")
        do {
            try harness.write(to: harnessURL, atomically: true, encoding: .utf8)
        } catch {
            expect(false, "Failed to write harness: \(error)")
            exit(1)
        }

        let (ccStatus, ccOut) = run("/usr/bin/env", ["swiftc", harnessURL.path, "-o", binURL.path])
        expect(ccStatus == 0, "Shipping ModelListParsing block compiles standalone: \(ccOut)")
        if ccStatus == 0 {
            let (runStatus, runOut) = run(binURL.path, [])
            expect(runStatus == 0, "ModelListParsing runtime checks failed:\n\(runOut)")
        }

        // Source-level wiring checks
        expect(apiSrc.contains("expectedProtocol: ModelListParsing.EndpointProtocol? = nil"),
               "OpenAIModelsAPI.fetchModels accepts defaulted expectedProtocol")
        expect(apiSrc.contains("ModelListParsing.isCompatible(entry: item, with: expectedProtocol)"),
               "OpenAIModelsAPI.performFetch filters entries with ModelListParsing.isCompatible")
        expect(apiSrc.contains(#""\(apiKey)|\(base)|\(expectedProtocol?.rawValue ?? "any")""#),
               "OpenAIModelsAPI.fetchModels keys cache on apiKey + base + expectedProtocol")
        expect(storeSrc.contains("expectedProtocol: .chatCompletions"),
               "ProviderConfigStore passes expectedProtocol: .chatCompletions")
        expect(storeSrc.contains("expectedProtocol: .responses"),
               "ProviderConfigStore passes expectedProtocol: .responses")

        if failures > 0 {
            print("\(failures) ModelProtocolFilter check(s) failed.")
            exit(1)
        }
        print("ModelProtocolFilter checks passed.")
    }
}
