import AppKit
import Testing
@testable import Toma

@MainActor
struct CursorMenuTests {
    @Test func cursorActions() throws {
        _ = NSApplication.shared
        var settings = CursorSettings()
        func menu() -> CursorMenu { CursorMenu(settings) { settings = $0 } }
        func choose(_ title: String) throws {
            let current = menu()
            let item = try #require(current.item(withTitle: tr(title)))
            try #require(item.isEnabled)
            current.performActionForItem(at: current.index(of: item))
        }

        #expect(menu().item(withTitle: tr("Show Cursor"))?.state == .on)
        try choose("Smooth Movement")
        #expect(settings.smooth && !settings.motionBlur)
        try choose("Motion Blur")
        try choose("Highlight Clicks")
        try choose("Hide When Idle")
        try choose("2×")
        #expect(settings == CursorSettings(smooth: true, motionBlur: true, highlightClicks: true,
                                           hideWhenIdle: true, scale: 2))
        let visible = settings
        try choose("Show Cursor")
        #expect(!settings.visible && !settings.usesEffects)
        #expect(menu().item(withTitle: tr("Motion Blur"))?.isEnabled == false)
        #expect(menu().item(withTitle: "1×")?.isEnabled == false)
        try choose("Show Cursor")
        #expect(settings == visible)
        try choose("Use System Cursor")
        #expect(settings == CursorSettings())
    }
}
