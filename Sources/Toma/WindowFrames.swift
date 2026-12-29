import AppKit

/// One front-to-back snapshot for the picker. Only geometry survives the lookup.
struct WindowFrames {
    private let frames: [CGRect]
    private let primaryTop: CGFloat

    static func current() -> WindowFrames {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                kCGNullWindowID) as? [[String: Any]] ?? []
        let toma = NSRunningApplication.runningApplications(withBundleIdentifier: "app.toma")
        return WindowFrames(windows, primaryTop: NSScreen.screens.first?.frame.maxY ?? 0,
                            excluding: Set(toma.map(\.processIdentifier)).union([getpid()]))
    }

    init(_ windows: [[String: Any]], primaryTop: CGFloat, excluding pids: Set<pid_t>) {
        self.primaryTop = primaryTop
        frames = windows.compactMap { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, !pids.contains(pid),
                  let level = info[kCGWindowLayer as String] as? Int,
                  level == NSWindow.Level.normal.rawValue || level == NSWindow.Level.floating.rawValue,
                  let alpha = info[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any] else { return nil }
            return CGRect(dictionaryRepresentation: bounds as CFDictionary)
        }
    }

    func region(at point: CGPoint, on screen: NSScreen) -> ScreenRegion? {
        guard let id = screen.displayID else { return nil }
        return region(at: point, displayFrame: screen.frame, scale: screen.backingScaleFactor, displayID: id)
    }

    func region(at point: CGPoint, displayFrame d: CGRect, scale: CGFloat, displayID: CGDirectDisplayID) -> ScreenRegion? {
        // Quartz uses a top-left origin. Hit-test there so the top edge belongs to the window.
        let mouse = CGPoint(x: point.x, y: primaryTop - point.y)
        let display = CGRect(x: d.minX, y: primaryTop - d.maxY, width: d.width, height: d.height)
        guard display.contains(mouse), let window = frames.first(where: { $0.contains(mouse) }) else { return nil }
        let visible = window.intersection(display).offsetBy(dx: -display.minX, dy: -display.minY)

        // Round inward, including on 1× displays where making an odd side even could leak a pixel.
        let x = ceil(visible.minX * scale), y = ceil(visible.minY * scale)
        let width = floor((visible.maxX * scale - x) / 2) * 2 / scale
        let height = floor((visible.maxY * scale - y) / 2) * 2 / scale
        let rect = CGRect(x: d.minX + x / scale, y: d.maxY - y / scale - height, width: width, height: height)
        return ScreenRegion(dragged: rect, displayFrame: d, scale: scale, displayID: displayID)
    }
}
