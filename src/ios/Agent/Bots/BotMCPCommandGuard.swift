//
//  BotMCPCommandGuard.swift
//  Psyche - Bot MCP allowlist check for shell commands (Agent/Bots)
//
//  A Bot's `allowedMCPServerIds` hides servers from the prompt, but the
//  `psyche-mcp-cli` that actually talks to them runs inside the iSH guest and
//  reads the global servers.json with no notion of a Bot. This guard closes
//  the honest-mistake path: before a `shell_execute` command runs, any
//  `psyche-mcp-cli <command> <server>` that names a server outside the Bot's
//  allowlist is refused.
//
//  It is a best-effort scope check on the command text, NOT a security
//  boundary: a model with a shell can still obfuscate the invocation
//  (variables, eval, scripts). Real isolation needs the CLI itself to receive
//  the allowlist. Foundation-only so it typechecks standalone via swiftc.
//

import Foundation

enum BotMCPCommandGuard {

    /// `psyche-mcp-cli` subcommands whose first positional argument is a server.
    nonisolated static let serverSubcommands: Set<String> = [
        "info", "tools", "ping", "call", "enable", "disable", "remove",
    ]

    /// Server ids named by `psyche-mcp-cli` invocations inside `command`.
    nonisolated static func referencedServers(inShellCommand command: String) -> [String] {
        // Break the line into rough words: shell separators become spaces and
        // quotes are dropped, so `a;psyche-mcp-cli call "srv" t` still parses.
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

            // Next two non-flag words: subcommand, then server.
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

    /// The first server in `command` that `allowed` does not include, or nil
    /// when the command is fine. `allowed == nil` means inherit all.
    nonisolated static func firstDisallowedServer(
        inShellCommand command: String,
        allowed: Set<String>?
    ) -> String? {
        guard let allowed else { return nil }
        return referencedServers(inShellCommand: command).first { !allowed.contains($0) }
    }
}
