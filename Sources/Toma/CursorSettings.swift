/// Snapshot once at the start of a capture. CLI overrides only affect that recording.
nonisolated struct CursorSettings: Codable, Equatable, Sendable {
    static let scales = [1.0, 1.5, 2.0]
    var visible = true
    var smooth = false
    var motionBlur = false
    var highlightClicks = false
    var hideWhenIdle = false
    var scale: Double = 1

    var usesEffects: Bool {
        visible && (smooth || motionBlur || highlightClicks || hideWhenIdle || scale != 1)
    }
}
