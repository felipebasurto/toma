import AppKit
import CoreMedia
import CoreVideo
import Testing
@testable import Toma

struct CursorRendererTests {
    let area = CGRect(x: -720, y: 120, width: 240, height: 160)
    let start = CGPoint(x: -680, y: 250), end = CGPoint(x: -580, y: 220)

    @Test func cropIncludesTheTopLeftPixelOnlyOnSharedEdges() {
        var motion = CursorMotion(settings: CursorSettings(smooth: true), bounds: area)
        let top = CGPoint(x: area.minX, y: area.maxY)
        let bottom = CGPoint(x: area.minX, y: area.minY)
        let right = CGPoint(x: area.maxX, y: area.midY)
        #expect(motion.update(at: 0, location: top, clicked: false).point == top)
        #expect(motion.update(at: 0.02, location: bottom, clicked: false).point == nil)
        #expect(motion.update(at: 0.04, location: right, clicked: false).point == nil)
    }

    @Test func smoothPathAndShutterUseElapsedTime() throws {
        let options = CursorSettings(smooth: true, motionBlur: true)
        var fast = CursorMotion(settings: options, bounds: area)
        #expect(fast.update(at: 0, location: start, clicked: false).point == start)
        var slow = fast
        let moving = fast.update(at: 1.0 / 60, location: end, clicked: false)
        let point = try #require(moving.point)
        #expect(point.x > start.x && point.x < end.x)
        #expect(moving.blur.dx > 0 && moving.blur.dy < 0)
        #expect(hypot(moving.blur.dx, moving.blur.dy) <= 18.001)

        let afterTwo = try #require(fast.update(at: 2.0 / 60, location: end, clicked: false).point)
        let afterOne = try #require(slow.update(at: 1.0 / 30, location: end, clicked: false).point)
        #expect(abs(afterTwo.x - afterOne.x) < 0.001)
        #expect(abs(afterTwo.y - afterOne.y) < 0.001)

        let outside = fast.update(at: 0.04, location: .zero, clicked: false)
        #expect(outside.point == nil)
        let entry = fast.update(at: 0.06, location: end, clicked: false)
        #expect(entry.point == end && entry.blur == .zero)
    }

    @Test func clickFollowsTheActualTargetAndIdleHidesTheArrow() {
        let options = CursorSettings(smooth: true, motionBlur: true, highlightClicks: true, hideWhenIdle: true)
        var motion = CursorMotion(settings: options, bounds: area)
        _ = motion.update(at: 0, location: start, clicked: false)
        let click = motion.update(at: 0.02, location: end, clicked: true)
        #expect(click.point == end && click.click == end && click.blur == .zero)
        let dragged = motion.update(at: 0.05, location: start, clicked: false)
        #expect(dragged.click == end && dragged.point != end)
        #expect(motion.update(at: 0.5, location: start, clicked: false).click == nil)
        let fade = motion.update(at: 2.15, location: start, clicked: false)
        #expect(abs(fade.opacity - 0.5) < 0.001)
        #expect(motion.update(at: 2.3, location: start, clicked: false).point == nil)
        #expect(motion.update(at: 2.32, location: start, clicked: true).point == start)
    }

    @MainActor
    @Test func renderMovesOnAStillScreenWithoutChangingTheSource() throws {
        let region = try #require(ScreenRegion(dragged: area, displayFrame: area, scale: 2, displayID: 1))
        let renderer = try CursorRenderer(region: region, settings: CursorSettings(motionBlur: true))
        let size = Recording.captureSize(region)
        var buffer: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, size.width, size.height, kCVPixelFormatType_32BGRA, nil, &buffer)
                     == kCVReturnSuccess)
        let screen = try #require(buffer)
        CVPixelBufferLockBaseAddress(screen, [])
        memset(CVPixelBufferGetBaseAddress(screen), 255, CVPixelBufferGetBytesPerRow(screen) * size.height)
        CVPixelBufferUnlockBaseAddress(screen, [])

        let still = CursorFrame(point: start)
        let first = try renderer.render(screen, frame: still, at: .zero, screenChanged: true)
        let firstImage = try #require(first?.imageBuffer)
        let pixels = try #require(changes(in: firstImage))
        // Retina, secondary display, 40 pt from left, 30 pt from top. The arrow extends down.
        #expect(abs(pixels.minX - 80) <= 12)
        #expect(abs(pixels.minY - 60) <= 12)
        #expect(pixels.maxY > 80)
        let duplicate = try renderer.render(screen, frame: still, at: CMTime(value: 1, timescale: 60), screenChanged: false)
        #expect(duplicate == nil)
        let blurred = CursorFrame(point: start, blur: CGVector(dx: 12, dy: 0))
        let time = CMTime(value: 2, timescale: 60)
        let moving = try renderer.render(screen, frame: blurred, at: time, screenChanged: false)
        #expect(moving?.presentationTimeStamp == time)
        let movingImage = try #require(moving?.imageBuffer)
        let trail = try #require(changes(in: movingImage))
        #expect(trail.minX < pixels.minX - 10)
        #expect(changes(in: screen) == nil)
        #expect(changes(in: firstImage) == pixels)
        let clear = try renderer.render(screen, frame: CursorFrame(), at: CMTime(value: 3, timescale: 60), screenChanged: false)
        #expect(clear?.imageBuffer === screen)

        let large = try CursorRenderer(region: region, settings: CursorSettings(scale: 2))
        let doubled = try large.render(screen, frame: still, at: .zero, screenChanged: true)
        let doubledImage = try #require(doubled?.imageBuffer)
        let enlarged = try #require(changes(in: doubledImage))
        #expect(enlarged.height > pixels.height * 1.7)
    }

    private func changes(in buffer: CVPixelBuffer) -> CGRect? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(buffer)!
        var rect = CGRect.null
        for y in 0..<CVPixelBufferGetHeight(buffer) {
            let row = (base + y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt32.self)
            for x in 0..<CVPixelBufferGetWidth(buffer) where row[x] != .max {
                rect = rect.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        return rect.isNull ? nil : rect
    }
}
