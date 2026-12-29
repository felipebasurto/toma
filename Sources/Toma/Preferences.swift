import AppKit
import AVFoundation

/// The few choices Toma remembers. The menu and the welcome window share these settings.
/// (The suggested format is not here: it is a by-product of saving, owned by Library.)
enum Preferences {
    enum GIFSize: String, CaseIterable {
        case sharp, light

        var title: String {
            switch self {
            case .sharp: tr("Sharp")
            case .light: tr("Light")
            }
        }

        var detail: String {
            switch self {
            case .sharp: tr("Full resolution, 20 fps")
            case .light: tr("640 px, 15 fps · for chats")
            }
        }

        var policy: GIFPolicy {
            switch self {
            case .sharp: GIFPolicy(framesPerSecond: 20, maxLongEdge: 1920)
            case .light: GIFPolicy(framesPerSecond: 15, maxLongEdge: 640)
            }
        }
    }

    enum Audio: String, CaseIterable {
        case none, system, systemAndMicrophone

        var title: String {
            switch self {
            case .none: tr("No Sound")
            case .system: tr("Mac Sound")
            case .systemAndMicrophone: tr("Mac Sound and Microphone")
            }
        }
    }

    /// nil → the folder macOS uses for screenshots.
    static var folder: URL? {
        get { UserDefaults.standard.url(forKey: "carpeta") }
        set { UserDefaults.standard.set(newValue, forKey: "carpeta") }
    }

    static var gifSize: GIFSize {
        get { GIFSize(rawValue: UserDefaults.standard.string(forKey: "tamañoGIF") ?? "") ?? .sharp }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "tamañoGIF") }
    }

    static var audio: Audio {
        get { Audio(rawValue: UserDefaults.standard.string(forKey: "sonido") ?? "") ?? .none }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "sonido") }
    }

    static var cursor: CursorSettings {
        get {
            guard let data = UserDefaults.standard.data(forKey: "cursor"),
                  let settings = try? JSONDecoder().decode(CursorSettings.self, from: data),
                  CursorSettings.scales.contains(settings.scale) else { return CursorSettings() }
            return settings
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "cursor")
            NotificationCenter.default.post(name: cursorDidChange, object: nil)
        }
    }

    static let cursorDidChange = Notification.Name("TomaCursorDidChange")

    /// Off by default: the area is recorded as soon as it is drawn. On: the area is shown and must be
    /// confirmed (Record, Redraw or Cancel) before recording starts.
    static var confirmsArea: Bool {
        get { UserDefaults.standard.bool(forKey: "confirmarArea") }
        set { UserDefaults.standard.set(newValue, forKey: "confirmarArea") }
    }

    /// Asks for the microphone when the user picks it, not in the middle of a recording.
    /// Falls back to system sound only if access is refused.
    static func choose(_ audio: Audio) {
        Preferences.audio = audio
        guard audio == .systemAndMicrophone else { return }
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            guard !granted else { return }
            Task { @MainActor in Preferences.audio = .system }
        }
    }

    /// "Save to: [📁 Desktop]". The button shows where recordings go and changes it.
    /// Shared by the welcome window and the area confirmation.
    static func folderRow() -> NSStackView {
        row(tr("Save to:"), button: FolderButton())
    }

    static func cursorRow() -> NSStackView {
        row(tr("Cursor:"), button: CursorButton())
    }

    private static func row(_ title: String, button: NSButton) -> NSStackView {
        let caption = NSTextField(labelWithString: title)
        caption.font = .systemFont(ofSize: 12)
        caption.textColor = .secondaryLabelColor
        let row = NSStackView(views: [caption, button])
        row.orientation = .horizontal
        row.spacing = 6
        return row
    }

    /// Lets the user pick the folder recordings go to.
    static func chooseFolder() {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = tr("Choose")
        panel.message = tr("Choose where to save recordings.")
        panel.directoryURL = Library.destination
        if panel.runModal() == .OK, let url = panel.url { folder = url }
    }
}

/// Shows the current destination (icon and name, full path on hover); a click picks another.
final class FolderButton: NSButton {
    init() {
        super.init(frame: .zero)
        bezelStyle = .push
        controlSize = .small
        font = .systemFont(ofSize: 12)
        imagePosition = .imageLeading
        target = self
        action = #selector(choose)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Re-reads the destination: it can change from the menu while the button is on screen.
    func refresh() {
        let url = Library.destination
        title = FileManager.default.displayName(atPath: url.path)
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = CGSize(width: 16, height: 16)
        image = icon
        toolTip = url.path
    }

    @objc private func choose() {
        Preferences.chooseFolder()
        refresh()
    }
}
