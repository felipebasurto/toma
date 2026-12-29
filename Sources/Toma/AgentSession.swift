import AppKit
import ImageIO
import UniformTypeIdentifiers

/// One foreground CLI invocation or one MCP stdio connection. Never drives the
/// person's menu-bar session, picks a new default format or opens a review card.
final class AgentSession {
    private var recording: Recording?
    private var completion: Task<Void, Never>?
    private var state: JSONObject = ["state": "idle"]
    private var closing = false

    struct Reply {
        let info: JSONObject
        var png: Data?
    }

    func call(_ tool: AgentTool, request: AgentRequest) async throws -> Reply {
        switch tool {
        case .displays:
            let screens = NSScreen.screens.compactMap { screen -> JSONObject? in
                guard let id = screen.displayID else { return nil }
                return ["id": id, "name": screen.localizedName, "primary": id == CGMainDisplayID(),
                        "width": Int(screen.frame.width), "height": Int(screen.frame.height), "scale": screen.backingScaleFactor]
            }
            return Reply(info: ["displays": screens, "screenAccess": CGPreflightScreenCaptureAccess(),
                                "coordinates": "display-local points from top left (one point per preview pixel)"])
        case .preview:
            let target = try request.output.map { _ in try request.destination() }
            if let target, target.pathExtension.lowercased() != "png" { throw AgentError("Preview output must end in .png.") }
            let region = try request.captureArea()
            guard CGPreflightScreenCaptureAccess() else { throw TomaError.permissionDenied }
            guard let image = await Recording.snapshot(region, pointResolution: true) else {
                throw AgentError("Could not capture preview. Check the display and Screen Recording permission.")
            }
            let bytes = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else {
                throw AgentError("Could not create PNG.")
            }
            CGImageDestinationAddImage(writer, image, nil)
            guard CGImageDestinationFinalize(writer) else { throw AgentError("Could not encode PNG.") }
            var info = Self.describe(region)
            info["width"] = image.width
            info["height"] = image.height
            if let target {
                try (bytes as Data).write(to: target, options: .withoutOverwriting)
                info["path"] = target.path
                return Reply(info: info)
            }
            return Reply(info: info, png: bytes as Data)
        case .start:
            guard completion == nil, !closing else { throw AgentError("A recording or export is already in progress.") }
            let url = try request.destination()
            guard let format = Format.allCases.first(where: { $0.fileExtension == url.pathExtension.lowercased() }) else {
                throw AgentError("Choose .mp4, .mov (HEVC) or .gif for the recording.")
            }
            if format == .gif, request.audio == "system" { throw AgentError("GIF cannot include audio. Use .mp4 or .mov.") }
            let region = try request.captureArea()
            let cursor = request.cursorSettings(over: Preferences.cursor)
            let cursorInfo = try JSONSerialization.jsonObject(with: JSONEncoder().encode(cursor))
            guard CGPreflightScreenCaptureAccess() else { throw TomaError.permissionDenied }
            let live = try await Recording.start(region, cursor: cursor, audio: request.audio == "system" ? .system : .none, format: format)
            recording = live
            let indicator = StatusItem(updater: Updater())
            indicator.onPress = { live.stop() }
            indicator.render(.recording(live, since: .now))
            let frame = Overlay.frame(around: region)
            state = Self.describe(region)
            state["path"] = url.path
            state["state"] = "recording"
            state["pid"] = getpid()
            state["cursor"] = cursorInfo
            state["audio"] = request.audio ?? "none"
            let timer = request.duration.map { seconds in
                Task {
                    try await Task.sleep(for: .seconds(max(0, seconds - live.elapsed)))
                    live.stop()
                }
            }
            completion = Task {
                let clip: Result<Clip, any Error>
                do { clip = .success(try await live.clip) }
                catch { clip = .failure(error) }
                timer?.cancel()
                frame.close()
                indicator.remove()
                recording = nil
                state["state"] = "saving"
                do {
                    let result = try clip.get()
                    try await save(result, to: url, format: format)
                    state["state"] = "saved"
                    state["duration"] = result.duration
                    state["droppedFrames"] = live.adaptation.droppedFrames
                } catch {
                    state["state"] = "failed"
                    state["error"] = AgentError.message(error)
                }
                completion = nil
            }
            if closing { live.stop() }
            return Reply(info: state)
        case .status:
            var info = state
            if let recording { info["elapsed"] = recording.elapsed }
            return Reply(info: info)
        case .stop:
            guard state["path"] != nil else { throw AgentError("No recording on this connection.") }
            recording?.stop()
            return await wait()
        }
    }

    func wait() async -> Reply {
        await completion?.value
        return Reply(info: state)
    }

    func close() async {
        closing = true
        recording?.stop()
        await completion?.value
    }

    private func save(_ clip: Clip, to url: URL, format: Format) async throws {
        do {
            try await Library.save(clip, as: format, to: url, rememberFormat: false)
        } catch {
            // A full disk or late collision must not cost the caller the original MP4.
            let fallback = FileManager.default.temporaryDirectory.appending(path: "Toma-\(UUID().uuidString).mp4")
            try FileManager.default.moveItem(at: clip.master, to: fallback)
            Library.discard(clip)
            state["recoveryMP4"] = fallback.path
            throw error
        }
    }

    private static func describe(_ region: ScreenRegion) -> JSONObject {
        let r = region.sourceRect
        let size = Recording.captureSize(region)
        return ["display": region.displayID, "region": [r.minX, r.minY, r.width, r.height],
                "videoWidth": size.width, "videoHeight": size.height]
    }
}
