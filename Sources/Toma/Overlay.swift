import AppKit

/// All of Toma's on-screen chrome while capturing: the selection veil and the recording frame.
/// One module because both share the same knowledge — borderless, above-everything windows
/// per screen — and both must stay out of the recording (guaranteed by Recording's filter
/// excluding Toma's own app, not by window flags here).
enum Overlay {
    /// Shows a faint veil on every screen with a crosshair, like ⇧⌘4.
    /// Drag draws a clear rectangle with its size in pixels ("1280 × 720") beside the cursor.
    /// Release → region; Esc, right-click, or a drag smaller than ScreenRegion.minimumSide → nil.
    /// Before dragging, Space frames a window and Return selects the display under the pointer.
    /// During a drag, Space moves the rectangle, ⇧ locks one axis, ⌥ grows from the center.
    ///
    /// Invariant: all veil windows are closed before this returns, on every path.
    static func select() async -> ScreenRegion? {
        await withCheckedContinuation { continuation in
            Selection(done: { continuation.resume(returning: $0) }).begin()
        }
    }

    enum Confirmation { case record, redraw, cancel }

    /// Asks whether the area outlined by `frame(around:)` is the right one. Shown only when
    /// Preferences.confirmsArea is on. `preview` is a still of exactly what will be recorded
    /// (Recording.snapshot); below it, where the file will go, changeable right there.
    /// Return records, Esc cancels, "Redraw" selects again.
    static func confirm(_ region: ScreenRegion, preview: CGImage?) -> Confirmation {
        NSApp.activate()
        let (width, height) = Recording.captureSize(region)
        let alert = NSAlert()
        alert.messageText = tr("Record this area?")
        alert.informativeText = tr("%d × %d px, exactly as shown. The red outline marks it on screen.", width, height)
        alert.accessoryView = confirmAccessory(preview: preview, aspect: CGFloat(width) / CGFloat(height))
        alert.addButton(withTitle: tr("Record"))
        alert.addButton(withTitle: tr("Redraw"))
        alert.addButton(withTitle: tr("Cancel")).keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .record
        case .alertSecondButtonReturn: return .redraw
        default: return .cancel
        }
    }

    /// The preview, fitted inside 300 × 190 pt with a hairline edge, and capture options.
    private static func confirmAccessory(preview: CGImage?, aspect: CGFloat) -> NSView {
        let width: CGFloat = 300
        var views: [NSView] = []
        if let preview {
            let fitted = aspect >= width / 190 ? CGSize(width: width, height: width / aspect)
                                               : CGSize(width: 190 * aspect, height: 190)
            let image = NSImageView(image: NSImage(cgImage: preview, size: fitted))
            image.imageScaling = .scaleProportionallyUpOrDown
            image.wantsLayer = true
            image.layer?.borderWidth = 1
            image.layer?.borderColor = NSColor.separatorColor.cgColor
            image.widthAnchor.constraint(equalToConstant: fitted.width).isActive = true
            image.heightAnchor.constraint(equalToConstant: fitted.height).isActive = true
            views.append(image)
        }
        views.append(Preferences.folderRow())
        views.append(Preferences.cursorRow())
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.widthAnchor.constraint(equalToConstant: width).isActive = true
        stack.layoutSubtreeIfNeeded()
        stack.frame = CGRect(origin: .zero, size: stack.fittingSize)
        return stack
    }

    /// Keep the click-through outline visible even at display edges. The capture filter
    /// excludes our windows, including the outline on a full-screen recording.
    static func frame(around region: ScreenRegion) -> FrameHandle {
        let window = chromeWindow(frame: region.frame.insetBy(dx: -2, dy: -2).intersection(region.displayFrame))
        window.ignoresMouseEvents = true
        window.contentView = HairlineView()
        window.orderFrontRegardless()
        return FrameHandle(window: window)
    }

    /// Owns the frame window. `close()` is idempotent; deinit also closes.
    final class FrameHandle {
        /// Same reason as Hotkey: deinit must run on macOS 15.3, without `isolated deinit`.
        private nonisolated(unsafe) var window: NSWindow?
        fileprivate init(window: NSWindow) { self.window = window }
        func close() { window?.orderOut(nil); window = nil }
        nonisolated deinit {
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated { window?.orderOut(nil) }
        }
    }

    fileprivate static func chromeWindow(frame: CGRect) -> NSWindow {
        let window = KeyableWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = .screenSaver
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return window
    }
}

private final class KeyableWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

private final class HairlineView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemRed.withAlphaComponent(0.9).setStroke()
        let path = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        path.lineWidth = 1
        path.stroke()
    }
}

/// One selection gesture across all screens. Owns the drag state (in AppKit global points) and
/// the veil windows; each veil only draws. Resolves exactly once, closing every window first.
private final class Selection {
    private let done: (ScreenRegion?) -> Void
    private var windows: [NSWindow] = []
    private var finished = false
    private var screenObserver: NSObjectProtocol?
    private var windowFrames: WindowFrames?
    private var highlighted: ScreenRegion?
    private var showHints = false
    private var pointerScreen: NSScreen?

    // Drag state. `anchor` is where the drag began (or its center with ⌥).
    private var screen: NSScreen?
    private var anchor: CGPoint = .zero
    private var pointer: CGPoint = .zero
    private var moving = false
    private var axisLock: AxisLock = .none
    private var fromCenter = false

    private enum AxisLock { case none, undecided(CGPoint), horizontal(CGFloat), vertical(CGFloat) }

    init(done: @escaping (ScreenRegion?) -> Void) { self.done = done }

    func begin() {
        NSApp.activate()
        for screen in NSScreen.screens {
            let window = Overlay.chromeWindow(frame: screen.frame)
            window.acceptsMouseMovedEvents = true
            window.contentView = VeilView(selection: self)
            window.makeKeyAndOrderFront(nil)
            windows.append(window)
        }
        hover(at: NSEvent.mouseLocation)
        windows.first { $0.screen == pointerScreen }?.makeKey()
        NSCursor.crosshair.push()
        // A quick drag should look exactly as it did before the shortcuts.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard let self, !finished, screen == nil else { return }
            showHints = true
            redraw()
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.finish(nil) } }
    }

    var isPickingWindow: Bool { windowFrames != nil }

    /// A fixed crop, whether snapped to a window or drawn by hand.
    var rect: CGRect? {
        if isPickingWindow { return highlighted?.frame }
        guard let screen else { return nil }
        let dx = abs(pointer.x - anchor.x), dy = abs(pointer.y - anchor.y)
        let raw = fromCenter
            ? CGRect(x: anchor.x - dx, y: anchor.y - dy, width: 2 * dx, height: 2 * dy)
            : CGRect(x: min(anchor.x, pointer.x), y: min(anchor.y, pointer.y), width: dx, height: dy)
        let clamped = raw.intersection(screen.frame)
        return clamped.isNull ? nil : clamped
    }

    /// What the recording would be, for the size label.
    var region: ScreenRegion? {
        if isPickingWindow { return highlighted }
        guard let screen, let rect else { return nil }
        return ScreenRegion(dragged: rect, on: screen)
    }

    func hint(on display: NSScreen?) -> String? {
        guard screen == nil, display == pointerScreen else { return nil }
        if isPickingWindow {
            guard let highlighted else { return tr("Point to a window   ·   Space to go back") }
            let size = Recording.captureSize(highlighted)
            return tr("Click to record %d × %d   ·   Space to go back", size.width, size.height)
        }
        return showHints ? tr("Drag for an area   ·   Space for a window   ·   ↩ for full screen") : nil
    }

    // MARK: events, forwarded by every veil

    func hover(at point: CGPoint) {
        guard screen == nil else { return }
        let display = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
        let target = display.flatMap { windowFrames?.region(at: point, on: $0) }
        guard display != pointerScreen || target != highlighted else { return }
        pointerScreen = display
        highlighted = target
        redraw()
    }

    func accept(at point: CGPoint) {
        guard screen == nil else { return }
        if isPickingWindow {
            // A window can move or disappear while the selector is open. Never
            // silently substitute a different crop, especially the whole display.
            let shown = highlighted
            windowFrames = .current()
            hover(at: point)
            if let shown, shown == highlighted { finish(shown) }
        } else if let display = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) {
            finish(ScreenRegion(dragged: display.frame, on: display))
        }
    }

    func mouseDown(at point: CGPoint) {
        if isPickingWindow { hover(at: point); return }
        screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
        anchor = point
        pointer = point
        fromCenter = NSEvent.modifierFlags.contains(.option)
        redraw()
    }

    func mouseDragged(to point: CGPoint) {
        if isPickingWindow { hover(at: point); return }
        guard screen != nil else { return }
        var point = point
        if moving {
            anchor.x += point.x - pointer.x
            anchor.y += point.y - pointer.y
        } else {
            switch axisLock {
            case .none: break
            case .undecided(let base):
                axisLock = abs(point.x - base.x) >= abs(point.y - base.y) ? .horizontal(base.y) : .vertical(base.x)
                return mouseDragged(to: point)
            case .horizontal(let y): point.y = y
            case .vertical(let x): point.x = x
            }
        }
        pointer = point
        redraw()
    }

    func mouseUp(at point: CGPoint) {
        if isPickingWindow { accept(at: point); return }
        guard screen != nil else { return }
        finish(region)
    }

    func modifiersChanged(_ flags: NSEvent.ModifierFlags) {
        guard screen != nil else { return }
        if flags.contains(.shift) {
            if case .none = axisLock { axisLock = .undecided(pointer) }
        } else {
            axisLock = .none
        }
        let center = flags.contains(.option)
        if center != fromCenter {
            // Keep the rectangle where it is visually: re-anchor at its center or its corner.
            if center {
                anchor = CGPoint(x: (anchor.x + pointer.x) / 2, y: (anchor.y + pointer.y) / 2)
            } else {
                anchor = CGPoint(x: 2 * anchor.x - pointer.x, y: 2 * anchor.y - pointer.y)
            }
            fromCenter = center
        }
        redraw()
    }

    func space(down: Bool) {
        if screen != nil { moving = down; return }
        guard down else { return }
        windowFrames = windowFrames == nil ? .current() : nil
        hover(at: NSEvent.mouseLocation)
        redraw()
    }

    func cancel() { finish(nil) }

    private func redraw() {
        for window in windows { window.contentView?.needsDisplay = true }
    }

    private func finish(_ region: ScreenRegion?) {
        guard !finished else { return }
        finished = true
        NSCursor.pop()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        for window in windows { window.orderOut(nil); window.contentView = nil }
        windows = []
        done(region)
    }
}

/// One per screen. Draws the faint veil, the clear selection with a hairline, and the size.
private final class VeilView: NSView {
    private let selection: Selection   // strong: the veils keep the gesture alive until finish()

    init(selection: Selection) {
        self.selection = selection
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseMoved],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    private func global(_ event: NSEvent) -> CGPoint {
        window!.convertPoint(toScreen: event.locationInWindow)
    }

    override func mouseMoved(with event: NSEvent) { selection.hover(at: global(event)) }
    override func mouseDown(with event: NSEvent) { selection.mouseDown(at: global(event)) }
    override func mouseDragged(with event: NSEvent) { selection.mouseDragged(to: global(event)) }
    override func mouseUp(with event: NSEvent) { selection.mouseUp(at: global(event)) }
    override func rightMouseDown(with event: NSEvent) { selection.cancel() }
    override func flagsChanged(with event: NSEvent) { selection.modifiersChanged(event.modifierFlags) }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 53: selection.cancel()                                   // Esc
        case 49: if !event.isARepeat { selection.space(down: true) }  // Space
        case 36, 76: if !event.isARepeat { selection.accept(at: NSEvent.mouseLocation) }
        default: break
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { selection.space(down: false) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let window else { return }
        let origin = window.frame.origin
        let local = selection.rect.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) }

        let veil = NSBezierPath(rect: bounds)
        veil.windingRule = .evenOdd
        if let local { veil.append(NSBezierPath(rect: local)) }
        NSColor(white: 0, alpha: local == nil ? 0.08 : 0.28).setFill()
        veil.fill()

        if selection.isPickingWindow, let local {
            // A fully transparent hole lets the click reach the app underneath.
            NSColor(white: 0, alpha: 0.01).setFill()
            local.fill()
        }
        if let hint = selection.hint(on: window.screen) { drawLabel(hint) }
        guard let local, local.intersects(bounds) else { return }
        let scale = window.backingScaleFactor
        let edge = NSBezierPath(rect: local.insetBy(dx: 0.5 / scale, dy: 0.5 / scale))
        edge.lineWidth = 1 / scale
        NSColor(white: 1, alpha: 0.9).setStroke()
        edge.stroke()

        guard !selection.isPickingWindow, let region = selection.region, region.displayID == window.screen?.displayID else { return }
        let size = Recording.captureSize(region)
        drawLabel("\(size.width) × \(size.height)", near: local)
    }

    /// A quiet capsule just below the bottom-right corner, flipped inside if it would leave the screen.
    private func drawLabel(_ text: String, near rect: CGRect? = nil) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: rect == nil ? 13 : 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let textSize = string.size()
        var box = CGRect(x: bounds.midX - textSize.width / 2 - 14, y: 80,
                         width: textSize.width + 28, height: textSize.height + 16)
        if let rect {
            box = CGRect(x: max(4, rect.maxX - textSize.width - 12), y: rect.minY - textSize.height - 10,
                         width: textSize.width + 12, height: textSize.height + 4)
            if box.minY < 4 { box.origin.y = rect.minY + 6 }
        }
        NSColor(white: 0, alpha: rect == nil ? 0.78 : 0.6).setFill()
        NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2).fill()
        string.draw(at: CGPoint(x: box.midX - textSize.width / 2, y: box.midY - textSize.height / 2))
    }
}
