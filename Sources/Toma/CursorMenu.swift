import AppKit

private extension CursorSettings {
    var title: String {
        guard visible else { return tr("Hidden") }
        return usesEffects ? tr("Arrow · %@×", scale.formatted()) : tr("System Cursor")
    }
}

/// Built fresh for each click, whether it came from the menu bar or the welcome window.
/// Hiding the pointer leaves the user's effects intact for the next time they show it.
nonisolated final class CursorMenu: NSMenu {
    private let save: @MainActor (CursorSettings) -> Void

    @MainActor
    init(_ settings: CursorSettings = Preferences.cursor,
         save: @escaping @MainActor (CursorSettings) -> Void = { Preferences.cursor = $0 }) {
        self.save = save
        super.init(title: tr("Cursor"))
        autoenablesItems = false

        func option(_ title: String, checked: Bool, enabled: Bool = true, subtitle: String? = nil,
                    change: (inout CursorSettings) -> Void) {
            let item = addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.subtitle = subtitle
            item.isEnabled = enabled
            item.state = checked ? .on : .off
            var next = settings
            change(&next)
            item.representedObject = next
        }

        option(tr("Show Cursor"), checked: settings.visible, subtitle: settings.title) { $0.visible.toggle() }
        addItem(.separator())
        func effect(_ title: String, _ key: WritableKeyPath<CursorSettings, Bool>) {
            option(title, checked: settings[keyPath: key], enabled: settings.visible) { $0[keyPath: key].toggle() }
        }
        effect(tr("Smooth Movement"), \.smooth)
        effect(tr("Motion Blur"), \.motionBlur)
        effect(tr("Highlight Clicks"), \.highlightClicks)
        effect(tr("Hide When Idle"), \.hideWhenIdle)
        addItem(.separator())
        addItem(.sectionHeader(title: tr("Cursor Size")))
        for scale in CursorSettings.scales {
            option("\(scale.formatted())×", checked: settings.scale == scale, enabled: settings.visible) { $0.scale = scale }
        }
        addItem(.separator())
        option(tr("Use System Cursor"), checked: false, enabled: settings.usesEffects) { $0 = CursorSettings() }
    }

    required init(coder: NSCoder) { fatalError() }

    @MainActor @objc private func choose(_ sender: NSMenuItem) {
        if let next = sender.representedObject as? CursorSettings { save(next) }
    }
}

/// The button also reflects changes made in the menu bar while Welcome stays open.
final class CursorButton: NSButton {
    init() {
        super.init(frame: .zero)
        bezelStyle = .push
        controlSize = .small
        font = .systemFont(ofSize: 12)
        image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        imagePosition = .imageTrailing
        target = self
        action = #selector(showMenu)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh(_:)),
                                               name: Preferences.cursorDidChange, object: nil)
        refresh(nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func refresh(_ notification: Notification?) {
        title = Preferences.cursor.title
        setAccessibilityLabel(tr("Cursor"))
        setAccessibilityValue(title)
    }

    @objc private func showMenu() {
        let origin = CGPoint(x: 0, y: isFlipped ? bounds.maxY + 3 : bounds.minY - 3)
        CursorMenu().popUp(positioning: nil, at: origin, in: self)
    }
}
