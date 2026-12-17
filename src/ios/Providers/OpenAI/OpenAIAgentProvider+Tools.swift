import Foundation
import CryptoKit
import os.log

extension OpenAIAgentProvider {
    // MARK: - Tool Conversion

    func convertToolsChatCompletions(_ tools: [AgentToolDefinition]) -> [[String: Any]] {
        tools.map { tool in
            var properties: [String: [String: Any]] = [:]
            for (name, param) in tool.parameters {
                // [T-user-ask] A structured param renders its nested schema.
                if let schema = param.schema {
                    var prop = schema.jsonSchema()
                    prop["description"] = param.description
                    properties[name] = prop
                    continue
                }
                var prop: [String: Any] = [
                    "type": param.type.rawValue,
                    "description": param.description,
                ]
                if let enumValues = param.enumValues {
                    prop["enum"] = enumValues
                }
                properties[name] = prop
            }

            return [
                "type": "function",
                "function": [
                    "name": tool.name,
                    "description": tool.description,
                    "parameters": [
                        "type": "object",
                        "properties": properties,
                        "required": tool.required,
                    ] as [String: Any],
                ] as [String: Any],
            ]
        }
    }

    func convertToolsResponsesAPI(_ tools: [AgentToolDefinition]) -> [[String: Any]] {
        tools.map { tool in
            var properties: [String: [String: Any]] = [:]
            for (name, param) in tool.parameters {
                // [T-user-ask] A structured param renders its nested schema.
                if let schema = param.schema {
                    var prop = schema.jsonSchema()
                    prop["description"] = param.description
                    properties[name] = prop
                    continue
                }
                var prop: [String: Any] = [
                    "type": param.type.rawValue,
                    "description": param.description,
                ]
                if let enumValues = param.enumValues {
                    prop["enum"] = enumValues
                }
                properties[name] = prop
            }

            return [
                "type": "function",
                "name": tool.name,
                "description": tool.description,
                "parameters": [
                    "type": "object",
                    "properties": properties,
                    "required": tool.required,
                ] as [String: Any],
            ]
        }
    }
}
