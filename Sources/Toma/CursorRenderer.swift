import AppKit
import CoreMedia
import CoreVideo

/// AppKit points throughout. Only the renderer needs to know the output resolution.
nonisolated struct CursorFrame: Equatable {
    var point: CGPoint?
    var blur = CGVector.zero
    var opacity = 1.0
    var click: CGPoint?
    var progress = 0.0
}

/// A time-based filter, so a change from 60 to 30 fps doesn't change the feel of the pointer.
nonisolated struct CursorMotion {
    let settings: CursorSettings
    let bounds: CGRect
    private var target: CGPoint?
    private var point: CGPoint?
    private var previousTime = 0.0
    private var lastActivity = 0.0
    private var pulse: (point: CGPoint, time: Double)?

    init(settings: CursorSettings, bounds: CGRect) {
        self.settings = settings
        self.bounds = bounds
    }

    mutating func update(at time: Double, location: CGPoint, clicked: Bool) -> CursorFrame {
        let dt = time - previousTime
        previousTime = time
        var frame = CursorFrame()
        // The top-left pixel belongs to the crop. CGRect.contains would instead include
        // the bottom boundary because AppKit's Y axis points upwards.
        if location.x >= bounds.minX, location.x < bounds.maxX,
           location.y > bounds.minY, location.y <= bounds.maxY {
            if clicked || target != location { lastActivity = time }
            target = location
            if clicked && settings.highlightClicks { pulse = (location, time) }
            let opacity = settings.hideWhenIdle ? min(1, max(0, (2.2 - (time - lastActivity)) / 0.2)) : 1
            if opacity > 0 {
                var next = location
                // Snap on entry and click. A ripple must mark the exact target, even mid-glide.
                if let point, !clicked, dt > 0, dt < 0.1 {
                    if settings.smooth {
                        let decay = exp(-dt / 0.035)
                        next.x += (point.x - location.x) * decay
                        next.y += (point.y - location.y) * decay
                        if hypot(next.x - location.x, next.y - location.y) < 0.15 { next = location }
                    }
                    if settings.motionBlur {
                        let dx = next.x - point.x, dy = next.y - point.y
                        let distance = hypot(dx, dy)
                        // 8 ms shutter, capped so a fast flick still leaves a legible arrow.
                        if distance > 0.5 {
                            let exposure = min(1, 0.008 / dt, 18 / distance)
                            frame.blur = CGVector(dx: dx * exposure, dy: dy * exposure)
                        }
                    }
                }
                point = next
                frame.point = next
                frame.opacity = opacity
            } else {
                point = nil
            }
        } else {
            // Don't fly in from the opposite edge when the pointer re-enters the crop.
            point = nil
            target = nil
        }
        if let pulse, time - pulse.time < 0.36 {
            frame.click = pulse.point
            frame.progress = (time - pulse.time) / 0.36
        }
        return frame
    }
}

/// Owned by Engine's serial queue. The original, cursor-free SCK surface stays pristine for
/// the next tick. All encoders share a single composited frame from a bounded pool.
nonisolated final class CursorRenderer {
    private var motion: CursorMotion
    private var previous: CursorFrame?
    // At most one mouse-down since the last frame. Using the event's position
    // keeps the pulse on the target even when the pointer has already moved.
    var pendingClick: CGPoint?
    private let image: CGImage
    private let sprite: CGRect
    private let width: Int, height: Int
    private let pool: CVPixelBufferPool
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    @MainActor
    init(region: ScreenRegion, settings: CursorSettings) throws {
        motion = CursorMotion(settings: settings, bounds: region.frame)
        (width, height) = Recording.captureSize(region)
        _ = NSApplication.shared // NSCursor's image is empty before AppKit starts, including in the CLI.
        let arrow = NSCursor.arrow, size = arrow.image.size, hot = arrow.hotSpot
        let scale = settings.scale
        sprite = CGRect(x: -hot.x * scale, y: (hot.y - size.height) * scale,
                        width: size.width * scale, height: size.height * scale)
        var rect = CGRect(x: 0, y: 0, width: sprite.width * region.scale, height: sprite.height * region.scale)
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var pool: CVPixelBufferPool?
        guard let image = arrow.image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess, let pool else {
            throw TomaError.streamFailed(underlying: "cursor setup")
        }
        self.image = image
        self.pool = pool
    }

    func sample(_ clean: CVPixelBuffer, at time: CMTime, screenChanged: Bool) throws -> CMSampleBuffer? {
        let frame = motion.update(at: time.seconds, location: pendingClick ?? NSEvent.mouseLocation, clicked: pendingClick != nil)
        pendingClick = nil
        return try render(clean, frame: frame, at: time, screenChanged: screenChanged)
    }

    func render(_ clean: CVPixelBuffer, frame: CursorFrame, at time: CMTime, screenChanged: Bool) throws -> CMSampleBuffer? {
        guard screenChanged || frame != previous else { return nil }
        let buffer = frame.point == nil && frame.click == nil ? clean : try composite(clean, frame: frame)
        let description = try CMVideoFormatDescription(imageBuffer: buffer)
        let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        let sample = try CMSampleBuffer(imageBuffer: buffer, formatDescription: description, sampleTiming: timing)
        previous = frame
        return sample
    }

    private func composite(_ source: CVPixelBuffer, frame: CursorFrame) throws -> CVPixelBuffer {
        let limit = [kCVPixelBufferPoolAllocationThresholdKey: Recording.queueDepth] as CFDictionary
        var output: CVPixelBuffer?
        guard CVPixelBufferGetWidth(source) == width, CVPixelBufferGetHeight(source) == height,
              CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA,
              CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &output) == kCVReturnSuccess,
              let output, CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else {
            throw TomaError.streamFailed(underlying: "cursor buffer")
        }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else {
            throw TomaError.streamFailed(underlying: "cursor source")
        }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        let srcStride = CVPixelBufferGetBytesPerRow(source), dstStride = CVPixelBufferGetBytesPerRow(output)
        let layout = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let src = CVPixelBufferGetBaseAddress(source), let dst = CVPixelBufferGetBaseAddress(output),
              let context = CGContext(data: dst, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: dstStride, space: colorSpace, bitmapInfo: layout) else {
            throw TomaError.streamFailed(underlying: "cursor context")
        }
        CVBufferPropagateAttachments(source, output)
        if srcStride == dstStride {
            memcpy(dst, src, height * srcStride)
        } else {
            for y in 0..<height { memcpy(dst + y * dstStride, src + y * srcStride, width * 4) }
        }
        let bounds = motion.bounds
        context.scaleBy(x: CGFloat(width) / bounds.width, y: CGFloat(height) / bounds.height)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        if let click = frame.click {
            let fade = 1 - frame.progress
            let radius = 7 + 21 * (1 - fade * fade)
            let circle = CGRect(x: click.x - radius, y: click.y - radius, width: 2 * radius, height: 2 * radius)
            context.setFillColor(red: 0.1, green: 0.56, blue: 1, alpha: 0.28 * fade)
            context.fillEllipse(in: circle)
            context.setLineWidth(2)
            context.setStrokeColor(red: 0.1, green: 0.56, blue: 1, alpha: fade)
            context.strokeEllipse(in: circle)
        }
        if let p = frame.point {
            let arrow = sprite.offsetBy(dx: p.x, dy: p.y)
            let length = hypot(frame.blur.dx, frame.blur.dy)
            if length > 0.5 {
                // Integrate over the shutter path, weighting recent samples more. No other
                // pixels are filtered: a fast gesture over text leaves every glyph sharp.
                let steps = Int(ceil(length * 1.5))
                for i in (1...steps).reversed() {
                    let t = Double(i) / Double(steps)
                    context.setAlpha(frame.opacity * (1.4 - t) / Double(steps))
                    context.draw(image, in: arrow.offsetBy(dx: -t * frame.blur.dx, dy: -t * frame.blur.dy))
                }
            }
            context.setAlpha(frame.opacity * (1 - min(0.45, length / 24)))
            context.draw(image, in: arrow)
        }
        return output
    }
}
