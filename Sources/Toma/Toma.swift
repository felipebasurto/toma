import AppKit

/// The whole product as one state machine with one verb.
///
/// `toggle()` is the only input (hotkey and menu-bar click both call it). `phase` is the only
/// state, owned here and nowhere else; StatusItem renders it, nothing else writes it.
/// A session is one linear async story — select, record, review, save — so the order of
/// events is readable top to bottom in `session()` instead of scattered across callbacks.
final class Toma {
    enum Phase {
        case idle
        /// Permission check, overlay up, or stream starting. Input is ignored: the overlay
        /// owns Esc/mouse, and a second press must not start a second session.
        case busy
        /// The stream is live. `since` drives the elapsed-time readout in the menu bar.
        case recording(Recording, since: ContinuousClock.Instant)
        /// The result card is on screen; it resolves itself (button, drag or timeout).
        case reviewing(ResultCard)
        /// The chosen file is being written; 0…1.
        case saving(Format, Double)
    }

    private(set) var phase: Phase = .idle {
        didSet {
            statusItem.render(phase)
            if case .saving(let format, let progress) = phase {
                savingBadge.render(format, progress: progress)
            } else {
                savingBadge.hide()
            }
        }
    }
    private let statusItem: StatusItem
    private let savingBadge = SavingBadge()
    private var activeSave: Task<Void, any Error>?
    private var saveWasCancelled = false
    /// The hotkey was pressed while the card was up: save it and go straight to a new selection.
    private var againAfterSaving = false

    init(updater: Updater) {
        statusItem = StatusItem(updater: updater)
        statusItem.onPress = { [unowned self] in toggle() }
        statusItem.onCancelSave = { [unowned self] in cancelSaving() }
        savingBadge.onCancel = { [unowned self] in cancelSaving() }
        statusItem.render(phase)
    }

    /// idle → start a session; recording → stop it; card up → keep it and start another.
    /// Idempotent per phase: pressing twice while recording stops once (Recording.stop is idempotent).
    func toggle() {
        switch phase {
        case .idle:
            phase = .busy
            Task {
                await session()
                phase = .idle
                if againAfterSaving {
                    againAfterSaving = false
                    toggle()
                }
            }
        case .recording(let recording, _):
            recording.stop()
        case .reviewing(let card):
            againAfterSaving = true
            card.commit()
        case .busy, .saving:
            break
        }
    }

    /// One capture, start to finish. Every exit path returns to `.idle` (set by `toggle`).
    private func session() async {
        guard Recording.ensureAccess() else { return }
        guard var region = await Overlay.select() else { return }    // Esc / tiny drag = nothing happened
        if Preferences.confirmsArea {
            guard let confirmed = await confirm(region) else { return }
            region = confirmed
        }

        let recording: Recording
        do { recording = try await Recording.start(region) } catch { return present(error) }
        let frame = Overlay.frame(around: region)
        phase = .recording(recording, since: .now)

        // Resolves after stop() *or* if the system/display ended the stream.
        let clip: Clip
        do { clip = try await recording.clip } catch { frame.close(); return present(error) }
        frame.close()

        let suggested = Library.preferredFormat
        Library.prepare(clip, as: suggested)                     // likely choice encodes while the card is up
        var choice = await review(clip, suggesting: suggested, autoSave: true)

        while true {
            switch choice {
            case .discard:
                Library.discard(clip)
                return
            case .delivered:
                return
            case .save(let format), .copy(let format):
                let copying = choice == .copy(format)
                do {
                    try await runSave(clip, as: format, copying: copying)
                    if copying { statusItem.flash() }
                    return
                } catch {
                    if saveWasCancelled {
                        choice = await review(clip, suggesting: format, autoSave: false)
                        continue
                    }
                    // Never lose a recording: if an export fails, the master still is a valid MP4.
                    guard format != .mp4 else { present(error); return }
                    do {
                        try await runSave(clip, as: .mp4, copying: false)
                        return
                    } catch {
                        if saveWasCancelled {
                            choice = await review(clip, suggesting: format, autoSave: false)
                            continue
                        }
                        present(error)
                        return
                    }
                }
            }
        }
    }

    private func review(_ clip: Clip, suggesting format: Format, autoSave: Bool) async -> ResultCard.Choice {
        let card = ResultCard(clip, suggesting: format, autoSave: autoSave)
        phase = .reviewing(card)
        return await card.choice()
    }

    private func runSave(_ clip: Clip, as format: Format, copying: Bool) async throws {
        saveWasCancelled = false
        savingBadge.prepare(screen: NSScreen.with(displayID: clip.region.displayID))
        phase = .saving(format, 0)
        let progress: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor [weak self] in
                guard let self, case .saving(let current, let previous) = self.phase, current == format else { return }
                let clamped = min(1, max(0, value))
                let percent = Int((clamped * 100).rounded(.down))
                guard clamped == 1 || percent != Int((previous * 100).rounded(.down)) else { return }
                self.phase = .saving(format, clamped)
            }
        }
        let operation = Task {
            if copying {
                try await Library.copy(clip, as: format, progress: progress)
            } else {
                _ = try await Library.save(clip, as: format, progress: progress)
            }
        }
        activeSave = operation
        do {
            try await operation.value
            activeSave = nil
        } catch {
            activeSave = nil
            throw error
        }
    }

    private func cancelSaving() {
        guard case .saving = phase else { return }
        saveWasCancelled = true
        activeSave?.cancel()
    }

    /// Shows the chosen area, outlined as it will be recorded, until the user records it, draws it
    /// again or cancels. Nil means nothing is recorded.
    private func confirm(_ first: ScreenRegion) async -> ScreenRegion? {
        var region = first
        while true {
            let preview = await Recording.snapshot(region)
            let frame = Overlay.frame(around: region)
            let choice = Overlay.confirm(region, preview: preview)
            frame.close()
            switch choice {
            case .record: return region
            case .redraw:
                guard let again = await Overlay.select() else { return nil }
                region = again
            case .cancel: return nil
            }
        }
    }

    /// The single place errors become UI: one localized NSAlert, one sentence, one button.
    private func present(_ error: any Error) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = (error as? TomaError)?.message ?? tr("Couldn't record.")
        alert.runModal()
    }
}

/// Every failure the user can see. Messages are localized copy (see Strings.swift), short, no jargon.
nonisolated enum TomaError: Error, Sendable {
    case permissionDenied
    case displayUnavailable
    case streamFailed(underlying: String)
    case exportFailed(underlying: String)

    var message: String {
        switch self {
        case .permissionDenied:   tr("Toma needs permission to record the screen.")
        case .displayUnavailable: tr("The display is no longer available.")
        case .streamFailed:       tr("The recording was interrupted.")
        case .exportFailed:       tr("Couldn't save the recording.")
        }
    }
}
