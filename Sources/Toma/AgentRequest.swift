import AppKit

typealias JSONObject = [String: Any]

nonisolated struct AgentError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }

    static func message(_ error: any Error) -> String {
        switch error {
        case TomaError.permissionDenied:
            "Screen Recording permission required. Run Toma request-access from this host. Allow recording in System Settings > Privacy & Security, then relaunch the host."
        case TomaError.displayUnavailable: "Display unavailable. List displays again."
        case TomaError.streamFailed(let reason): "Capture failed: \(reason)"
        case TomaError.exportFailed(let reason): "Export failed: \(reason)"
        default: String(describing: error)
        }
    }
}

/// Both transports use the same validated arguments and capture coordinates. The CLI
/// accepts --kebab-case, MCP uses snake_case. A preview pixel is one display point.
enum AgentTool: String, CaseIterable {
    case displays = "toma_displays"
    case preview = "toma_preview"
    case start = "toma_start"
    case status = "toma_status"
    case stop = "toma_stop"

    var description: String {
        switch self {
        case .displays: "List display IDs, sizes in points and screen recording permission. Captures no pixels."
        case .preview: "Return a PNG of a display or region. Use its top-left pixel coordinates for toma_start. Take previews only with the user's permission."
        case .start: "Start recording a display or region to a new local file. Returns once live. Call toma_stop on this connection to finish early. Silent unless audio is system."
        case .status: "Return the current recording state or last export result on this connection."
        case .stop: "Stop and save this connection's recording, returning the final path and duration."
        }
    }

    var properties: [String: JSONObject] {
        guard self == .preview || self == .start else { return [:] }
        var fields: [String: JSONObject] = [
            "display": ["type": "integer", "description": "ID from toma_displays. Defaults to the primary display."],
            "region": ["type": "string", "description": "x,y,width,height or window:x,y for the fixed rectangle of the window at that point. Whole display points from top left. Omit for the entire display."],
        ]
        if self == .start {
            fields["output"] = ["type": "string", "description": "New absolute file path ending in .mp4 (H.264), .mov (HEVC) or .gif."]
            fields["duration"] = ["type": "number", "minimum": 0.1, "maximum": 86400, "description": "Stop automatically after this many seconds. Defaults to 300 for MCP."]
            fields["audio"] = ["type": "string", "enum": ["none", "system"]]
            fields["cursor_scale"] = ["type": "number", "enum": CursorSettings.scales]
            for key in ["cursor", "smooth", "motion_blur", "highlight_clicks", "hide_when_idle"] {
                fields[key] = ["type": "boolean"]
            }
        }
        return fields
    }

    var descriptor: JSONObject {
        let schema: JSONObject = ["type": "object", "properties": properties, "additionalProperties": false,
                                  "required": self == .start ? ["output"] : []]
        return ["name": rawValue, "description": description, "inputSchema": schema]
    }
}

struct AgentRequest: Decodable {
    let display: UInt32?
    let region: String?
    let output: String?
    let duration: Double?
    let audio: String?
    let cursor: Bool?
    let smooth: Bool?
    let motionBlur: Bool?
    let highlightClicks: Bool?
    let hideWhenIdle: Bool?
    let cursorScale: Double?

    static func parse(_ args: JSONObject, for tool: AgentTool, cli: Bool = false) throws -> Self {
        var fields = tool.properties
        if cli && tool == .preview { fields["output"] = ["type": "string"] }
        for (key, value) in args {
            guard fields[key] != nil, !(value is NSNull) else { throw AgentError("Invalid option: \(key)") }
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let request: Self
        do {
            request = try decoder.decode(Self.self, from: JSONSerialization.data(withJSONObject: args))
        } catch { throw AgentError("Invalid value type. Check the tool schema or run Toma --help.") }
        if let n = request.duration, !(0.1...86400).contains(n) { throw AgentError("duration must be 0.1–86400 seconds.") }
        if let n = request.cursorScale, !CursorSettings.scales.contains(n) { throw AgentError("cursor_scale must be 1, 1.5 or 2.") }
        if let audio = request.audio, !["none", "system"].contains(audio) { throw AgentError("audio must be none or system.") }
        if tool == .start || (cli && tool == .preview) {
            guard let path = request.output, !path.isEmpty, !path.contains("\0"), cli || path.hasPrefix("/") else {
                throw AgentError("Provide an output file path (absolute for MCP).")
            }
        }
        return request
    }

    func cursorSettings(over defaults: CursorSettings) -> CursorSettings {
        CursorSettings(visible: cursor ?? defaults.visible, smooth: smooth ?? defaults.smooth,
                       motionBlur: motionBlur ?? defaults.motionBlur, highlightClicks: highlightClicks ?? defaults.highlightClicks,
                       hideWhenIdle: hideWhenIdle ?? defaults.hideWhenIdle, scale: cursorScale ?? defaults.scale)
    }

    func destination() throws -> URL {
        guard let output else { throw AgentError("Missing output path.") }
        let url = URL(fileURLWithPath: (output as NSString).expandingTildeInPath).standardizedFileURL
        let fm = FileManager.default
        var directory: ObjCBool = false
        let parent = url.deletingLastPathComponent().path
        guard fm.fileExists(atPath: parent, isDirectory: &directory), directory.boolValue, fm.isWritableFile(atPath: parent) else {
            throw AgentError("Output folder must exist and be writable: \(parent)")
        }
        guard !fm.fileExists(atPath: url.path) else { throw AgentError("Output already exists: \(url.path)") }
        return url
    }

    func captureArea() throws -> ScreenRegion {
        let id = display ?? CGMainDisplayID()
        guard let screen = NSScreen.with(displayID: id) else { throw TomaError.displayUnavailable }
        return try Self.area(region, in: screen.frame, scale: screen.backingScaleFactor, id: id)
    }

    static func area(_ raw: String?, in bounds: CGRect, scale: CGFloat, id: CGDirectDisplayID,
                     windows: @MainActor () -> WindowFrames = WindowFrames.current) throws -> ScreenRegion {
        var rect = CGRect(origin: .zero, size: bounds.size)
        if let raw {
            let prefix = "window:"
            let snap = raw.hasPrefix(prefix)
            let parts = raw.dropFirst(snap ? prefix.count : 0).split(separator: ",", omittingEmptySubsequences: false)
            let values = parts.compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == (snap ? 2 : 4), values.count == parts.count, values.allSatisfy({ $0 >= 0 }) else {
                throw AgentError("Use x,y,width,height or window:x,y in whole points from the display's top left.")
            }
            if snap {
                let point = CGPoint(x: bounds.minX + CGFloat(values[0]), y: bounds.maxY - CGFloat(values[1]))
                guard let target = windows().region(at: point, displayFrame: bounds, scale: scale, displayID: id) else {
                    throw AgentError("No window at this point on display \(id).")
                }
                return target
            }
            rect = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
        }
        guard rect.maxX <= bounds.width, rect.maxY <= bounds.height else {
            throw AgentError("Region outside display \(id) (\(Int(bounds.width))×\(Int(bounds.height)) points).")
        }
        // Never expand an explicit crop to capture an extra row or column outside it.
        let width = floor(rect.width * scale / 2) * 2 / scale
        let height = floor(rect.height * scale / 2) * 2 / scale
        let global = CGRect(x: bounds.minX + rect.minX, y: bounds.maxY - rect.minY - height, width: width, height: height)
        guard let region = ScreenRegion(dragged: global, displayFrame: bounds, scale: scale, displayID: id) else {
            throw AgentError("Region must be at least 8×8 points.")
        }
        return region
    }
}
