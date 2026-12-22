import Foundation

// MARK: - Tool Preflight + JSON Repair

extension AIChatViewModel {

    // MARK: - Tool Preflight Validation

    /// Reject tool calls that have empty args or are missing required fields BEFORE the tool helper runs.
    // MARK: - JSON Repair (T-tool-json-repair b2c4f8a6)

    /// Outcome of running the JSON-repair strategies on a tool call's args.
    struct ToolArgsRepairOutcome {
        let args: [String: Any]
        let repairs: [String]
    }

    /// Attempt to salvage a malformed / incomplete tool call's args BEFORE the preflight validator rejects
    /// it.
    static func repairToolArgs(
        name: String,
        args: [String: Any],
        rawTail: String?,
        tools: [AgentToolDefinition]
    ) -> ToolArgsRepairOutcome {
        guard let toolDef = tools.first(where: { $0.name == name }) else {
            return ToolArgsRepairOutcome(args: args, repairs: [])
        }
        var working = args
        var repairs: [String] = []

        if working.isEmpty, let tail = rawTail?.trimmingCharacters(in: .whitespacesAndNewlines), !tail.isEmpty {
            let suffixes: [String] = [
                "", "\"", "\"}", "\"]}", "}", "}}", "]}", "]}}", "]", "]]"
            ]
            for suffix in suffixes {
                let candidate = tail + suffix
                guard let data = candidate.data(using: .utf8),
                      let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    continue
                }
                working = parsed
                repairs.append("truncation+\(suffix.isEmpty ? "noop" : suffix)")
                break
            }
        }

        for field in toolDef.required {
            guard let raw = working[field] else { continue }
            if raw is String { continue }
            if raw is NSNull {
                working.removeValue(forKey: field)
                repairs.append("null-strip:\(field)")
                continue
            }
            if raw is [Any] || raw is [String: Any] { continue }
            let coerced: String?
            if let n = raw as? NSNumber {
                if CFGetTypeID(n) == CFBooleanGetTypeID() {
                    coerced = n.boolValue ? "true" : "false"
                } else {
                    coerced = n.stringValue
                }
            } else if let b = raw as? Bool {
                coerced = b ? "true" : "false"
            } else {
                let desc = String(describing: raw)
                coerced = desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : desc
            }
            if let coerced, !coerced.isEmpty {
                working[field] = coerced
                repairs.append("type-coerce:\(field)")
            }
        }

        let schemaFields = Set(toolDef.parameters.keys)
        for field in toolDef.required {
            if working[field] != nil { continue }
            var bestKey: String? = nil
            for key in working.keys.sorted() {
                if schemaFields.contains(key) { continue }
                if levenshteinAtMostOne(key, field) {
                    bestKey = key
                    break
                }
            }
            if let bestKey {
                working[field] = working.removeValue(forKey: bestKey)
                repairs.append("fuzzy:\(bestKey)->\(field)")
            }
        }

        return ToolArgsRepairOutcome(args: working, repairs: repairs)
    }

    /// `true` iff Levenshtein edit distance between `a` and `b` is ≤ 1 (case-insensitive).
    private static func levenshteinAtMostOne(_ a: String, _ b: String) -> Bool {
        let aLower = a.lowercased()
        let bLower = b.lowercased()
        if aLower == bLower { return true }
        let ac = Array(aLower)
        let bc = Array(bLower)
        let diff = ac.count - bc.count
        if diff > 1 || diff < -1 { return false }
        if ac.count == bc.count {
            var mismatches = 0
            for i in 0..<ac.count where ac[i] != bc[i] {
                mismatches += 1
                if mismatches > 1 { return false }
            }
            return mismatches == 1
        }
        let (longer, shorter) = ac.count > bc.count ? (ac, bc) : (bc, ac)
        var i = 0, j = 0
        var skipped = false
        while i < longer.count && j < shorter.count {
            if longer[i] == shorter[j] {
                i += 1; j += 1
            } else if !skipped {
                i += 1; skipped = true
            } else {
                return false
            }
        }
        return true
    }

    /// Fields that stay in each tool's `required` list (so the schema keeps nudging the model to always
    /// emit them - `tool_title` drives the live pill header) but must not block the call when absent.
    nonisolated static let preflightNonBlockingFields: Set<String> = ["tool_title"]

    /// (tool name → field names) where an EMPTY STRING is a semantically valid value and must not be
    /// treated as "missing".
    nonisolated static let preflightEmptyStringAllowedFields: [String: Set<String>] = [
        "file_edit": ["new_string"],
    ]

    nonisolated static func preflightEmptyStringAllowed(tool: String, field: String) -> Bool {
        preflightEmptyStringAllowedFields[tool]?.contains(field) ?? false
    }

    nonisolated static func preflightValidateToolCall(name: String,
                                                      args: [String: Any],
                                                      tools: [AgentToolDefinition]) -> String? {
        guard let toolDef = tools.first(where: { $0.name == name }) else {
            return nil
        }
        let enforced = toolDef.required.filter { !Self.preflightNonBlockingFields.contains($0) }
        if args.isEmpty && !enforced.isEmpty {
            return "Tool '\(name)' was called with empty arguments {} but requires: \(enforced.joined(separator: ", "))."
        }
        var missing: [String] = []
        for field in enforced {
            guard let raw = args[field], !(raw is NSNull) else {
                missing.append(field)
                continue
            }
            if let s = raw as? String, s.isEmpty,
               !Self.preflightEmptyStringAllowed(tool: name, field: field) {
                missing.append(field)
            }
        }
        if !missing.isEmpty {
            return "Tool '\(name)' is missing required parameter(s): \(missing.joined(separator: ", "))."
        }
        return nil
    }

}
