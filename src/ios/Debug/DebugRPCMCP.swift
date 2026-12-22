#if DEBUG
import Foundation

/// Debug JSON-RPC surface for MCP server configuration.
@MainActor
enum DebugRPCMCP {

    /// `debug.mcp.list` → the current in-memory server list (what's actually active), each with transport +
    /// enabled state.
    static func list() -> [String: Any] {
        let servers = MCPStore.shared.servers.map { s -> [String: Any] in
            var d: [String: Any] = [
                "id": s.id,
                "enabled": s.enabled,
            ]
            if let note = s.note { d["note"] = note }
            if let url = s.url { d["url"] = url }
            if let command = s.command { d["command"] = command }
            if let args = s.args { d["args"] = args }
            if let env = s.env { d["env"] = env }
            if let headers = s.headers { d["headers"] = headers }
            if let createdAt = s.createdAt { d["createdAt"] = createdAt }
            d["transport"] = s.isHTTP ? "http" : (s.isSTDIO ? "stdio" : "unknown")
            return d
        }
        return ["count": servers.count, "servers": servers]
    }

    /// `debug.mcp.import` → import server(s) from a Claude-style JSON blob (`{"mcpServers": {...}}` or a
    /// bare `{...}` map).
    static func importJSON(params: [String: Any]) throws -> [String: Any] {
        guard let json = params["json"] as? String, !json.isEmpty else {
            throw DebugRPCErr(-32602, "Missing required 'json' (string): the MCP config text, e.g. {\"mcpServers\": {...}}.")
        }
        let imported = try MCPStore.shared.importJSON(json)
        return [
            "ok": true,
            "importedCount": imported.count,
            "importedIds": imported.map { $0.id },
            "allServerIds": MCPStore.shared.servers.map { $0.id },
        ]
    }

    /// `debug.mcp.delete` → remove a server by id from the live list + file.
    static func delete(params: [String: Any]) throws -> [String: Any] {
        guard let id = params["id"] as? String, !id.isEmpty else {
            throw DebugRPCErr(-32602, "Missing required 'id' (string): the server name to delete.")
        }
        let existed = MCPStore.shared.servers.contains { $0.id == id }
        MCPStore.shared.delete(id: id)
        return [
            "ok": true,
            "deleted": existed,
            "id": id,
            "allServerIds": MCPStore.shared.servers.map { $0.id },
        ]
    }
}
#endif
