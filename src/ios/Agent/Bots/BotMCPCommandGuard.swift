//
//  BotMCPCommandGuard.swift
//  Psyche
//

import Foundation

enum BotMCPCommandGuard {

    /// `psyche-mcp-cli` subcommands whose first positional argument is a server.
    nonisolated static let serverSubcommands: Set<String> = [
        "info", "tools", "ping", "call", "enable", "disable", "remove",
    ]

    /// Server ids named by `psyche-mcp-cli` invocations inside `command`.
    nonisolated static func referencedServers(inShellCommand command: String) -> [String] {
        var cleaned = ""
        cleaned.reserveCapacity(command.count)
        for ch in command {
            switch ch {
            case ";", "|", "&", "(", ")", "`", "\n", "\r", "\t", "{", "}":
                cleaned.append(" ")
            case "\"", "'":
                continue
            default:
                cleaned.append(ch)
            }
        }
        let words = cleaned.split(separator: " ", omittingEmptySubsequences: true).map(String.init)

        var servers: [String] = []
        var i = 0
        while i < words.count {
            let basename = words[i].split(separator: "/").last.map(String.init) ?? words[i]
            guard basename == "psyche-mcp-cli" else { i += 1; continue }

            var positional: [String] = []
            var j = i + 1
            while j < words.count, positional.count < 2 {
                let w = words[j]
                if w.split(separator: "/").last.map(String.init) == "psyche-mcp-cli" { break }
                if !w.hasPrefix("-") { positional.append(w) }
                j += 1
            }
            if positional.count == 2, serverSubcommands.contains(positional[0]) {
                servers.append(positional[1])
            }
            i = max(j, i + 1)
        }
        return servers
    }

    /// The first server in `command` that `allowed` does not include, or nil when the command is fine.
    /// `allowed == nil` means inherit all.
    nonisolated static func firstDisallowedServer(
        inShellCommand command: String,
        allowed: Set<String>?
    ) -> String? {
        guard let allowed else { return nil }
        return referencedServers(inShellCommand: command).first { !allowed.contains($0) }
    }
}
