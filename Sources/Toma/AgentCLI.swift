import AppKit

enum AgentCLI {
    // Finder and login-item launches can include Cocoa flags such as -psn_… or -AppleLanguages.
    nonisolated static var isCommand: Bool {
        guard let arg = CommandLine.arguments.dropFirst().first else { return false }
        return !arg.hasPrefix("-") || arg.hasPrefix("--") || arg == "-h"
    }

    static let help = """
    Toma — record a Mac display or region. Commands emit newline-delimited JSON.
      Toma displays
      Toma request-access       Request Screen Recording permission from macOS
      Toma preview [area] --output frame.png
      Toma record [area] --output clip.mp4 [--duration seconds] [options]
      Toma mcp                  Serve tools on stdin/stdout until the client disconnects.

    Area: --display ID (default primary) --region x,y,width,height (default whole display)
    Use --region window:x,y to fit a fixed area to the window at a point in the preview.
    Coordinates are whole points from the display's top left. One preview pixel = one point.
    Recording: .mp4 (H.264), .mov (HEVC), .gif. Only new files, in an existing folder.
    Without --duration, stop via the menu bar, Ctrl-C or SIGTERM. Stop finalizes the clip.
      --audio none|system       Default none
      --cursor on|off           Cursor settings default to the app's preferences
      --smooth on|off           --motion-blur on|off
      --highlight-clicks on|off --hide-when-idle on|off
      --cursor-scale 1|1.5|2
    """

    static func parse(_ args: [String]) throws -> (AgentTool, AgentRequest) {
        let tool: AgentTool
        switch args.first {
        case "displays": tool = .displays
        case "preview": tool = .preview
        case "record": tool = .start
        default: throw AgentError("Unknown command. Run Toma --help.")
        }
        var values: JSONObject = [:]
        var rest = args.dropFirst().makeIterator()
        while let flag = rest.next() {
            let key = flag.dropFirst(2).replacingOccurrences(of: "-", with: "_")
            guard flag.hasPrefix("--"), values[key] == nil, let value = rest.next(), !value.hasPrefix("--") else {
                throw AgentError("Expected a single --option value pair for \(flag).")
            }
            switch tool.properties[key]?["type"] as? String {
            case "boolean":
                guard value == "on" || value == "off" else { throw AgentError("\(flag) must be on or off.") }
                values[key] = value == "on"
            case "integer":
                guard let id = UInt32(value) else { throw AgentError("\(flag) must be a display ID.") }
                values[key] = id
            case "number":
                guard let n = Double(value), n.isFinite else { throw AgentError("\(flag) must be a number.") }
                values[key] = n
            default: values[key] = value
            }
        }
        return (tool, try AgentRequest.parse(values, for: tool, cli: true))
    }

    static func run(_ args: [String]) async -> Never {
        if args.count == 1, ["help", "-h", "--help"].contains(args[0]) { print(help); exit(0) }
        if args == ["request-access"] {
            let granted = CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
            try? await write(["screenAccess": granted])
            exit(granted ? 0 : 1)
        }
        let session = AgentSession()
        let serving = args == ["mcp"]
        signal(SIGPIPE, SIG_IGN)
        let signals = [SIGINT, SIGTERM, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                Task {
                    await session.close()
                    if serving { finish(0) }
                }
            }
            source.resume()
            return source
        }
        do {
            if serving {
                try await MCPServer.serve(session)
            } else {
                let (tool, request) = try parse(args)
                let reply = try await session.call(tool, request: request)
                try await write(reply.info)
                if tool == .start {
                    let result = await session.wait()
                    try await write(result.info)
                    if result.info["error"] != nil { finish(1) }
                }
            }
            await session.close()
            withExtendedLifetime(signals) { finish(0) }
        } catch {
            await session.close()
            if !serving { try? await write(["error": AgentError.message(error)]) }
            finish(1)
        }
    }

    private static func finish(_ status: Int32) -> Never {
        try? FileManager.default.removeItem(at: Library.scratch)
        exit(status)
    }

    static func write(_ value: JSONObject) async throws {
        var data = try JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes, .sortedKeys])
        data.append(0x0a)
        // A slow client reading a large preview must not block the stop button or timer.
        try await Task.detached { [data] in
            try FileHandle.standardOutput.write(contentsOf: data)
        }.value
    }
}
