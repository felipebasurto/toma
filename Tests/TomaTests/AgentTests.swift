import AppKit
import Testing
@testable import Toma

@MainActor
struct AgentTests {
    @Test func coordinatesMatchPreviewPixelsOnSecondaryRetinaDisplay() throws {
        let bounds = CGRect(x: -1200, y: 170, width: 1200, height: 900)
        let region = try AgentRequest.area("100,50,401,251", in: bounds, scale: 2, id: 37)
        #expect(region.displayID == 37)
        #expect(region.frame == CGRect(x: -1100, y: 769, width: 401, height: 251))
        #expect(region.sourceRect == CGRect(x: 100, y: 50, width: 401, height: 251))
        #expect(region.pixelSize.width == 802 && region.pixelSize.height == 502)
        let odd = try AgentRequest.area("100,50,401,251", in: bounds, scale: 1, id: 37)
        #expect(odd.sourceRect == CGRect(x: 100, y: 50, width: 400, height: 250))
        let full = try AgentRequest.area(nil, in: bounds, scale: 2, id: 37)
        #expect(full.frame == bounds)
    }

    @Test func invalidAreasNeverBecomeFullDisplayCaptures() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        for raw in ["", "1,2,,3", "100,0,500,700", "700,0,200,100", "-1,1,20,20", "0,0,7,100",
                    "100,2.1,50,50", "0,0,0,0", "1,1,8,8,10", "0,0,\(Int.max),20"] {
            #expect(throws: AgentError.self) { try AgentRequest.area(raw, in: bounds, scale: 2, id: 1) }
        }
    }

    @Test func cliAndMCPUseTheSameCursorOverrides() throws {
        let (tool, cli) = try AgentCLI.parse(["record", "--display", "12", "--region", "10,20,100,100",
                                               "--output", "Demo 1.mp4", "--duration", "1.5", "--cursor", "on",
                                               "--motion-blur", "on", "--smooth", "off", "--cursor-scale", "1.5"])
        #expect(tool == .start && cli.display == 12 && cli.duration == 1.5)
        let mcp = try AgentRequest.parse(["output": "/tmp/Demo 1.mp4", "motion_blur": true, "cursor": true,
                                          "smooth": false, "cursor_scale": 1.5], for: .start)
        let saved = CursorSettings(visible: false, smooth: true, highlightClicks: true)
        let expected = CursorSettings(motionBlur: true, highlightClicks: true, scale: 1.5)
        #expect(cli.cursorSettings(over: saved) == expected)
        #expect(mcp.cursorSettings(over: saved) == expected)
        #expect(!saved.visible && !saved.usesEffects)
    }

    @Test func invalidArgumentsFailBeforeCapture() {
        for args in [["record"], ["preview"], ["displays", "--output", "a"], ["preview", "--output", "a", "--cursor", "off"],
                     ["record", "--output", "a", "--cursor", "maybe"], ["record", "--duration", "nan", "--output", "a"],
                     ["record", "--output", "a", "--duration", "0"], ["record", "--output", "a", "--cursor-scale", "3"],
                     ["record", "--output", "a", "--output", "b"], ["record", "--output", "a", "--regions", "0,0,8,8"]] {
            #expect(throws: AgentError.self) { try AgentCLI.parse(args) }
        }
        let bad: [JSONObject] = [["output": "relative.mp4"], ["output": "/tmp/a.mp4", "cursor": 1],
                                 ["output": "/tmp/a.mp4", "region": NSNull()], ["output": "/tmp/a.mp4", "display": -1]]
        for args in bad { #expect(throws: AgentError.self) { try AgentRequest.parse(args, for: .start) } }
    }

    @Test func neverOverwriteExistingOutput() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).mp4")
        let bytes = Data("original".utf8)
        try bytes.write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        let request = try AgentRequest.parse(["output": url.path], for: .start)
        #expect(throws: AgentError.self) { try request.destination() }
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test func mcpDiscoveryAndErrorsDoNotStartAStream() async throws {
        let session = AgentSession()
        func reply(_ request: String) async -> JSONObject? {
            await MCPServer.respond(to: request, session: session)
        }
        let initialize = await reply(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#)
        #expect((initialize?["result"] as? JSONObject)?["protocolVersion"] as? String == "2025-06-18")
        let list = await reply(#"{"jsonrpc":"2.0","id":"abc","method":"tools/list"}"#)
        #expect(list?["id"] as? String == "abc")
        let tools = try #require((list?["result"] as? JSONObject)?["tools"] as? [JSONObject])
        #expect(tools.compactMap { $0["name"] as? String } == ["toma_displays","toma_preview","toma_start","toma_status","toma_stop"])
        let ignored = await reply(#"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"toma_start"}}"#)
        #expect(ignored == nil)
        let missing = await reply(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"toma_start"}}"#)
        #expect((missing?["result"] as? JSONObject)?["isError"] as? Bool == true)
        let malformed = await reply("oops")
        #expect((malformed?["error"] as? JSONObject)?["code"] as? Int == -32700)
        let stop = await reply(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"toma_stop"}}"#)
        #expect((stop?["result"] as? JSONObject)?["isError"] as? Bool == true)
    }
}
