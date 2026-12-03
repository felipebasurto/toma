import AppKit

final class SavingBadge {
    var onCancel: () -> Void = {}

    private var panel: NSPanel?
    private var ring: ProgressRingView?
    private var label: NSTextField?
    private var screen: NSScreen?
    private var format: Format?
    private var progress = 0.0
    private var showTask: Task<Void, Never>?

    func prepare(screen: NSScreen?) {
        self.screen = screen
    }

    func render(_ format: Format, progress: Double) {
        self.format = format
        self.progress = progress
        update()
        guard panel == nil else { return }
        scheduleShow()
    }

    func hide() {
        showTask?.cancel()
        showTask = nil
        format = nil
        panel?.orderOut(nil)
        panel = nil
        ring = nil
        label = nil
    }

    private func scheduleShow() {
        guard showTask == nil else { return }
        showTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled, self.format != nil else { return }
            self.showTask = nil
            self.show()
        }
    }

    private func show() {
        guard panel == nil, let format else { return }
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let sample = "\(tr("Saving %@…", format.label)) 100%"
        let textWidth = ceil((sample as NSString).size(withAttributes: [.font: font]).width)
        let size = CGSize(width: max(150, textWidth + 69), height: 34)
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let content = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
        content.material = .popover
        content.state = .active
        content.blendingMode = .behindWindow
        content.wantsLayer = true
        content.layer?.cornerRadius = size.height / 2
        content.layer?.cornerCurve = .continuous
        content.layer?.masksToBounds = true
        panel.contentView = content

        let ring = ProgressRingView()
        ring.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(ring)

        let label = NSTextField(labelWithString: "")
        label.font = font
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(label)

        let cancelImage = NSImage(systemSymbolName: "xmark", accessibilityDescription: tr("Cancel Saving"))!
        let cancel = NSButton(image: cancelImage, target: self, action: #selector(cancelPressed))
        cancel.isBordered = false
        cancel.contentTintColor = .secondaryLabelColor
        cancel.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        cancel.imageScaling = .scaleProportionallyDown
        cancel.toolTip = tr("Cancel Saving")
        cancel.setAccessibilityLabel(tr("Cancel Saving"))
        cancel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(cancel)

        NSLayoutConstraint.activate([
            ring.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 11),
            ring.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            ring.widthAnchor.constraint(equalToConstant: 18),
            ring.heightAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: ring.trailingAnchor, constant: 7),
            label.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: cancel.leadingAnchor, constant: -4),
            cancel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -5),
            cancel.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            cancel.widthAnchor.constraint(equalToConstant: 24),
            cancel.heightAnchor.constraint(equalToConstant: 24),
        ])

        self.panel = panel
        self.ring = ring
        self.label = label
        update()
        place(panel)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.alphaValue = 1
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }
    }

    private func update() {
        guard let format else { return }
        let clamped = min(1, max(0, progress))
        let percent = Int((clamped * 100).rounded(.down))
        label?.stringValue = "\(tr("Saving %@…", format.label)) \(percent)%"
        ring?.progress = clamped
    }

    private func place(_ panel: NSPanel) {
        guard let screen = self.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        panel.setFrameOrigin(CGPoint(x: visible.maxX - panel.frame.width - 16, y: visible.minY + 16))
    }

    @objc private func cancelPressed() {
        onCancel()
    }
}

private final class ProgressRingView: NSView {
    var progress = 0.0 {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let inset = bounds.insetBy(dx: 2, dy: 2)
        let center = CGPoint(x: inset.midX, y: inset.midY)
        let radius = min(inset.width, inset.height) / 2
        let track = NSBezierPath(ovalIn: inset)
        track.lineWidth = 1.8
        NSColor.labelColor.withAlphaComponent(0.22).setStroke()
        track.stroke()
        let arc = NSBezierPath()
        arc.appendArc(withCenter: center, radius: radius,
                      startAngle: 90, endAngle: 90 - 360 * max(0.02, progress), clockwise: true)
        arc.lineWidth = 1.8
        arc.lineCapStyle = .round
        NSColor.labelColor.setStroke()
        arc.stroke()
    }
}
