import Foundation

/// Local stdio only. Each client owns one session. A start returns immediately after
/// the first frame so the same client can operate the Mac, inspect status and stop.
enum MCPServer {
    private static let versions = ["2026-07-28", "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let identity = ["name": "Toma", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"]
    private static let capabilities = ["tools": JSONObject()]

    static func serve(_ session: AgentSession) async throws {
        for try await line in FileHandle.standardInput.bytes.lines {
            if let reply = await respond(to: line, session: session) {
                try await AgentCLI.write(reply)
            }
        }
    }

    static func respond(to line: String, session: AgentSession) async -> JSONObject? {
        var id: Any = NSNull()
        func failure(_ code: Int, _ message: String, data: JSONObject? = nil) -> JSONObject {
            var error: JSONObject = ["code": code, "message": message]
            error["data"] = data
            return ["jsonrpc": "2.0", "id": id, "error": error]
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed) else {
            return failure(-32700, "Parse error")
        }
        guard let rpc = json as? JSONObject, rpc["jsonrpc"] as? String == "2.0",
              let method = rpc["method"] as? String else { return failure(-32600, "Invalid Request") }
        guard let requestID = rpc["id"] else { return nil } // Never invoke a tool from a notification.
        guard requestID is String || (requestID is NSNumber && CFGetTypeID(requestID as CFTypeRef) != CFBooleanGetTypeID()) else {
            return failure(-32600, "Invalid request ID")
        }
        id = requestID
        let params = rpc["params"] as? JSONObject ?? [:]
        let meta = params["_meta"] as? JSONObject
        let version = meta?["io.modelcontextprotocol/protocolVersion"] as? String
        if let version, version != versions[0] {
            return failure(-32022, "Unsupported protocol version", data: ["requested": version, "supported": versions])
        }
        var result: JSONObject
        switch method {
        case "server/discover":
            result = ["supportedVersions": versions, "capabilities": capabilities,
                      "_meta": ["io.modelcontextprotocol/serverInfo": identity]]
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            let negotiated = versions.dropFirst().contains(requested) ? requested : versions[1]
            result = ["protocolVersion": negotiated, "capabilities": capabilities, "serverInfo": identity]
        case "ping":
            result = [:]
        case "tools/list":
            result = ["tools": AgentTool.allCases.map(\.descriptor)]
        case "tools/call":
            guard let name = params["name"] as? String, let tool = AgentTool(rawValue: name),
                  let args = (params["arguments"] ?? JSONObject()) as? JSONObject else {
                return failure(-32602, "Unknown tool or invalid arguments")
            }
            do {
                var requestArgs = args
                if tool == .start, args["duration"] == nil { requestArgs["duration"] = 300 }
                let request = try AgentRequest.parse(requestArgs, for: tool)
                let reply = try await session.call(tool, request: request)
                let data = try JSONSerialization.data(withJSONObject: reply.info, options: .withoutEscapingSlashes)
                var content: [JSONObject] = [["type": "text", "text": String(decoding: data, as: UTF8.self)]]
                if let png = reply.png { content.append(["type": "image", "mimeType": "image/png", "data": png.base64EncodedString()]) }
                result = ["content": content, "isError": reply.info["error"] != nil]
            } catch {
                result = ["content": [["type": "text", "text": AgentError.message(error)]], "isError": true]
            }
        default: return failure(-32601, "Method not found")
        }
        if version != nil || method == "server/discover" { result["resultType"] = "complete" }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }
}
