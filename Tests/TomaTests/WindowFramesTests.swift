import AppKit
import Testing
@testable import Toma

@MainActor
struct WindowFramesTests {
    let display = CGRect(x: 0, y: 0, width: 1200, height: 900)

    private func window(_ rect: CGRect, pid: pid_t = 5, level: NSWindow.Level = .normal,
                        alpha: Double = 1) -> [String: Any] {
        [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: level.rawValue,
         kCGWindowAlpha as String: alpha, kCGWindowBounds as String: rect.dictionaryRepresentation]
    }

    @Test func frontmostVisibleWindowWins() {
        let panel = CGRect(x: 200, y: 120, width: 301, height: 151)
        let back = CGRect(x: 100, y: 50, width: 700, height: 500)
        let frames = WindowFrames([
            window(display, pid: 7), window(display, level: .screenSaver), window(display, alpha: 0),
            window(panel, level: .floating), window(back)
        ], primaryTop: 900, excluding: [7])
        func hit(_ x: CGFloat, _ y: CGFloat) -> CGRect? {
            frames.region(at: CGPoint(x: x, y: y), displayFrame: display, scale: 1, displayID: 1)?.sourceRect
        }
        #expect(hit(200, 780) == CGRect(x: 200, y: 120, width: 300, height: 150))
        #expect(hit(501, 740) == back)
        #expect(hit(40, 100) == nil)
    }

    @Test func clipsToSecondaryDisplayAndSnapsInwardAtRetinaScale() throws {
        let left = CGRect(x: -1200, y: 570, width: 1200, height: 800)
        let windowBounds = CGRect(x: -320.25, y: -430.5, width: 542, height: 241.5)
        let frames = WindowFrames([window(windowBounds)], primaryTop: 900, excluding: [])
        let point = CGPoint(x: -200, y: 1220)
        let region = try #require(frames.region(at: point, displayFrame: left, scale: 2, displayID: 9))
        #expect(region.displayID == 9)
        #expect(region.sourceRect == CGRect(x: 880, y: 39.5, width: 320, height: 241))
        #expect(region.pixelSize.width == 640 && region.pixelSize.height == 482)
        #expect(frames.region(at: point, displayFrame: display, scale: 2, displayID: 1) == nil)
    }

    @Test func tinyVisibleSliverDoesNotSelectTheWindowBehindIt() {
        let edge = CGRect(x: -200, y: 10, width: 207, height: 100)
        let frames = WindowFrames([window(edge), window(display)], primaryTop: 900, excluding: [])
        #expect(frames.region(at: CGPoint(x: 5, y: 830), displayFrame: display, scale: 2, displayID: 1) == nil)
    }

    @Test func agentUsesPreviewCoordinatesAndNeverFallsBackToFullScreen() throws {
        let frame = CGRect(x: 140, y: 90, width: 640, height: 360)
        let windows = WindowFrames([window(frame)], primaryTop: 900, excluding: [])
        func select(_ raw: String) throws -> ScreenRegion {
            try AgentRequest.area(raw, in: display, scale: 2, id: 1) { windows }
        }
        let region = try select("window:200,120")
        #expect(region.sourceRect == frame)
        #expect(region.pixelSize.width == 1280 && region.pixelSize.height == 720)
        for bad in ["window:", "window:2,3", "window:200,,120", "window:200,120,8,8", "window:200,-1"] {
            #expect(throws: AgentError.self) { try select(bad) }
        }
    }
}
