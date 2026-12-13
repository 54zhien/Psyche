//
//  BotMCPCommandGuardChecks.swift
//  PsycheTests - standalone checks for the Bot MCP shell-command guard
//
//  Runs with:
//    xcrun swiftc src/ios/Agent/Bots/BotMCPCommandGuard.swift \
//      src/ios/PsycheTests/Standalone/BotMCPCommandGuardChecks.swift \
//      -o /tmp/psyche-bot-mcp-guard-checks
//
//  Foundation only on purpose, like BotPhase1Checks.
//

import Foundation

@main
enum BotMCPCommandGuardChecks {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func servers(_ command: String) -> [String] {
        BotMCPCommandGuard.referencedServers(inShellCommand: command)
    }

    static func main() {
        expect(servers("psyche-mcp-cli tools github") == ["github"], "tools <server>")
        expect(servers("psyche-mcp-cli call github create_issue '{\"a\":1}'") == ["github"], "call <server> <tool>")
        expect(servers("psyche-mcp-cli --pretty tools github") == ["github"], "leading flag is skipped")
        expect(servers("/usr/local/bin/psyche-mcp-cli ping \"my-server\"") == ["my-server"], "full path + quotes")
        expect(servers("cd /tmp && psyche-mcp-cli info a; psyche-mcp-cli tools b | head") == ["a", "b"], "chained commands")
        expect(servers("echo $(psyche-mcp-cli tools c)") == ["c"], "command substitution")
        expect(servers("psyche-mcp-cli enable evil") == ["evil"], "enable names a server")
        expect(servers("psyche-mcp-cli list").isEmpty, "list names no server")
        expect(servers("psyche-mcp-cli").isEmpty, "bare invocation")
        expect(servers("psyche-mcp-cli tools").isEmpty, "missing server")
        expect(servers("ls -la /var/psyche").isEmpty, "unrelated command")

        let allowed: Set<String> = ["github"]
        expect(
            BotMCPCommandGuard.firstDisallowedServer(
                inShellCommand: "psyche-mcp-cli tools github", allowed: allowed) == nil,
            "allowed server passes")
        expect(
            BotMCPCommandGuard.firstDisallowedServer(
                inShellCommand: "psyche-mcp-cli tools github; psyche-mcp-cli call slack post", allowed: allowed) == "slack",
            "disallowed server is reported")
        expect(
            BotMCPCommandGuard.firstDisallowedServer(
                inShellCommand: "psyche-mcp-cli call slack post", allowed: nil) == nil,
            "nil allowlist inherits everything")
        expect(
            BotMCPCommandGuard.firstDisallowedServer(
                inShellCommand: "psyche-mcp-cli tools github", allowed: []) == "github",
            "empty allowlist blocks every server")

        if failures > 0 {
            print("\(failures) Bot MCP command guard check(s) failed.")
            exit(1)
        }
        print("Bot MCP command guard checks passed.")
    }
}
