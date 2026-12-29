# Toma: rationale ("decide after you see it")

## Problem

The user wants ⇧⌘4 for video: pick a region, record it, and get an MP4 or a GIF, with nothing else on top. The shape is not obvious for four reasons. (1) ScreenCaptureKit records one display per stream, in display-local top-left points. AppKit draws in global bottom-left points. Retina needs pixel sizes, and H.264 needs even pixel sizes. Getting any of these conversions wrong gives a video that is offset by a few pixels or slightly blurry. (2) Toma's own windows (the selection veil, the recording frame, the result card) must never appear in the video. (3) Screen Recording permission (TCC) only takes effect after a relaunch, and the user must not find that out after dragging a region. (4) "MP4 or GIF" is a choice, and every choice adds UI. The design question is when to ask it so that it costs the user close to nothing. Constraints: macOS 15.3 or later (Sequoia 15.3 through the current release), Swift 6.2, SwiftPM only, no dependencies, English and Spanish UI (the system language picks; English is the fallback).

## Usage (caller's view)

**The user's flow (the product):**

1. Press **⌥⇧⌘4** anywhere, or click the circle in the menu bar and choose **Grabar zona**. If permission is missing, an alert appears before any overlay: *"Toma necesita permiso para grabar la pantalla."* It has two buttons, **Abrir Ajustes** and **Salir**.
2. The screens dim and the cursor becomes a crosshair. Drag a rectangle, press Space and click a window, or press Return for the display under the pointer. All three choose a fixed region. While dragging, Space moves the rectangle, ⇧ locks an axis and ⌥ grows from the center. Esc, a right-click, or a tiny drag cancels.
3. Recording starts at once unless area confirmation is enabled. A 1-pt hairline marks the region, staying inside the display at its edges, and the menu bar shows **■ 0:07**.
4. Stop with **⌥⇧⌘4** again, or by clicking **■ 0:07**. These are the same two actions that started the recording.
5. A thumbnail slides in at the bottom right, where screenshot thumbnails appear, and plays the clip in a loop. Under it are two words, **MP4 · GIF**. The format you used last time is highlighted.
   - Click a word: the file is saved in that format.
   - Ignore the card for 5 s, or swipe it away: the file is saved in the highlighted format.
   - Esc or ×: the recording is discarded.
6. The file goes to the same folder as your screenshots (Escritorio by default) with Apple's naming: `Grabación de pantalla 2026-10-15 a las 21.03.12.mp4`.

There are no preferences window, no format setting and no countdown. Audio, trimming and an editor are also left out.

**Internal call sites:**

```swift
// App.swift — the whole wiring
let toma = Toma()
hotkey = Hotkey(.optionShiftCommand4) { toma.toggle() }

// Toma.session() — one capture as one linear story
guard Recording.ensureAccess(), let region = await Overlay.select() else { return }
let recording = try await Recording.start(region)
let frame = Overlay.frame(around: region)
phase = .recording(recording, since: .now)
let clip = try await recording.clip            // after stop() or if the system ended the stream
frame.close(); phase = .reviewing
switch await ResultCard.present(clip, suggesting: Library.preferredFormat) {
case .save(let format): try await Library.save(clip, as: format)
case .discard:          clip.discard()
}

// toggle() while recording
recording.stop()                               // idempotent
```

## Shape

Eight files, one target (`Sources/Toma/`). Default isolation is `MainActor`, and the off-main types are marked `nonisolated`.

| File | Owns | Public surface |
|---|---|---|
| `App.swift` | wiring, the Carbon hotkey | `Hotkey(.optionShiftCommand4) { }` |
| `Toma.swift` | **the only state** (`Phase`), the session story, error presentation | `toggle()`, `phase` (read-only) |
| `Region.swift` | all coordinate knowledge | `ScreenRegion(dragged:on:)`, `sourceRect`, `pixelSize` |
| `Overlay.swift` | selection veil and recording frame | `select() async -> ScreenRegion?`, `frame(around:)` |
| `WindowFrames.swift` | front-to-back window bounds shared by the picker and agent commands | `current()`, `region(at:on:)` |
| `Recording.swift` | everything about ScreenCaptureKit and TCC | `ensureAccess()`, `start(_:)`, `stop()`, `clip` |
| `ResultCard.swift` | the after-recording card | `present(_:suggesting:) async -> Choice` |
| `Library.swift` | destination, naming, remembered format, GIF policy and encoder | `save(_:as:)`, `preferredFormat` |
| `StatusItem.swift` | menu bar rendering | `render(phase)`, `onPress` |

**Data first.** There are four domain types: `ScreenRegion` (where), `Recording` (live), `Clip` (finished, unsaved), and `Format` (what). Each step of the flow takes one of them and returns the next. You can follow the data from input to output by reading `Toma.session()`.

**Load-bearing decisions:**

- **`ScreenRegion` can only be built in a capturable state.** Its only initializer clamps the rectangle to one display, snaps it to the pixel grid, makes the pixel dimensions even, and rejects slivers. It stores AppKit global coordinates once and computes `sourceRect` and `pixelSize` from them. No second copy exists that could drift. Every Retina, multi-display and odd-size bug has one home (per encode-lessons-in-structure, single source of truth).
- **The format is a property of the save, not of the recording.** The recording always produces one MP4 master: H.264, native pixels, up to 60 fps, sRGB. Saving as MP4 is an atomic move, with no re-encode and no quality loss. GIF is derived from the master. This is why the choice can come *after* recording. It also means one recording path, one temp file and no format branching in capture.
- **One way to choose a format.** The card is the only format UI. `preferredFormat` has a single writer, `Library.save` (it is the last format actually saved), so no setting is needed: a GIF-heavy user does nothing and gets GIFs (per single-owner state).
- **Self-exclusion is done by the capture filter.** `SCContentFilter(display:excludingApplications:[Toma])` keeps the veil, the frame and the card out of the video. Window flags are not used for this, because `sharingType = .none` is not reliable with ScreenCaptureKit on recent macOS. The frame is also drawn *outside* the region as a second safeguard.
- **`Recording.clip` resolves however the recording ends.** It resolves after `stop()`, after the system's own stop control, or when a display is unplugged, and in each case it returns the finalized file recorded so far. `stop()` is idempotent and non-blocking (per make-operations-idempotent). The controller needs no separate stop signal, which leaves one path rather than two.
- **Permission is checked before the overlay appears**, so the user never draws a region that cannot be recorded.
- **Crash halfway:** masters live in `$TMPDIR/Toma`, and `removeStaleMasters()` runs at launch. A crash can lose a recording, but it never leaves junk where the user can see it.

**Interface depth.** `Recording` hides SCShareableContent lookup, display matching, self-exclusion, stream configuration, the recording output, delegate-to-async bridging, system-initiated stops and TCC. It does this behind four members, and it exposes no ScreenCaptureKit type. `Library.save` hides the destination folder lookup, Apple-style naming, collision suffixes, the remembered format and a GIF encoder (frame pacing, downscaling, dedup of identical frames, loop metadata) behind one call. `Overlay.select()` is a single `await` that returns a region or `nil`. The widest surface is `Toma.Phase`, and only StatusItem reads it.

**What it does not do:** audio, window-mode capture, countdown, trimming, an editor, clipboard copy, custom shortcuts, quality settings, cloud upload, or a Dock icon. The GIF policy (20 fps, longest edge 960 px, infinite loop) is fixed on purpose. 20 fps gives an exact 5/100 s GIF delay, whereas 30 fps would judder.

**Typecheck:** `swiftc -typecheck -default-isolation MainActor -swift-version 6 -target arm64-apple-macos15.3 -sdk $(xcrun --show-sdk-path) Sources/Toma/*.swift` passes with no warnings, and `swift build` links. `build.sh` wraps the binary into `Toma.app` (with an LSUIElement Info.plist and `NSScreenCaptureUsageDescription`) and signs it ad hoc.

## Synthesis decision

Two runners (Opus, Sonnet; a Fable runner was stopped for cost). They converged on the same core shape: one state owner with one verb, a validated region type, SCRecordingOutput writing one MP4 master, the app excluding itself through the capture filter, and the format chosen *after* recording on a screenshot-style thumbnail. That agreement is strong evidence for the shape.

**Base: candidate 1 (Opus).** It had the deeper modules (`Recording.clip` resolves however the stream ends, and `stop()` is idempotent), ⇧⌘4's exact modifiers, a GIF policy argued from first principles (20 fps = an exact 5/100 s delay), and a single save path where MP4 is a move.

**Grafts from candidate 2 (Sonnet):**
- Drag-out of the thumbnail (an `NSFilePromiseProvider` that writes in the suggested format). Candidate 1 had listed it as an open question.
- Visible GIF progress, folded in as a `Toma.Phase.saving(Double)` that the menu bar renders as a ring, so state keeps one owner.

**Rejected from candidate 2:** saving the MP4 before asking. It writes a file the user may not want and turns GIF into "a second file next to the first".

**Resolved open questions during implementation:** SCRecordingOutput honours `sourceRect` at native Retina pixels on macOS 26 (verified: 802×502 output for a 401×251 pt region, pixel-identical to `screencapture -R`). Signing with the Apple Development identity keeps the TCC grant across rebuilds. The hotkey pressed while the card is up saves in the suggested format and opens a new selection. If GIF encoding fails, the master is saved as MP4 instead of being lost.

## Revision 1.1

Requested: choose the folder, more export options, lighter files, better GIFs, faster, more polish.

- **Choices live in the menu, not a window.** `Preferences` is the single owner of folder, GIF size and sound. The menu writes them; Library and Recording read them. The suggested format stays a by-product of saving.
- **Formats: MP4 (H.264) · HEVC (MOV) · GIF, plus copy.** The master stays a high-bitrate SCRecordingOutput MP4. MP4 and HEVC are quality-targeted re-encodes (`AVVideoQualityKey` 0.6 / 0.55), measured at 5.5× and 10× lighter with text unchanged to the eye. All audio tracks are mixed into one AAC track. `Library.prepare` starts encoding the suggested format while the card is up, so the common choice saves in about 0 s. A mismatched or discarded prepare is cancelled and cleaned up.
- **A custom GIF encoder** (`GIF.swift`) replaces ImageIO:
  - a sequential `Differ` that compares against what the viewer sees, with noise tolerance and edge-aware redraw;
  - parallel per-frame encoding: changed-rectangle frames with transparency, exact palettes for ≤ 255 colours, dominant colours mapped without dither, median cut plus ¾ Floyd–Steinberg for the rest.
  - Results: about 2× faster than ImageIO, mean error 1.3/255 against the source, and no ImageIO speckles. Sizes are similar to ImageIO on worst-case content (full-frame scrolling over a gradient) and smaller on typical UI. "Ligero" (640 px, 15 fps) is the size lever.
- **Recording got cheaper.** The placeholder stream output was removed. A 4 s capture at 60 fps uses 0.13 s of CPU.
- **Bug found and fixed:** the result card never slid on-screen, because `animator().setFrameOrigin` does not animate on NSWindow. `setFrame(_:display:)` is used now. Windows no longer use `sharingType = .none`: the capture filter already excludes Toma, and that flag also hid the card from screenshots and from Zoom.

## Revision 1.6: encode while recording

Requested: better-looking recordings that save faster, reasoned from first principles. This supersedes the "one SCRecordingOutput master, formats derived on save" decision above.

**Measured first.** A benchmark (deterministic animated content with a frame-number barcode, a lossless BGRA capture of the same region as ground truth, frames matched by barcode; PSNR over RGB, SSIM on luma) found three problems in the 1.5 engine:

1. **Colours were wrong.** SCRecordingOutput converted the sRGB frames to the BT.709 tone curve and tagged them 709. Players that don't colour-manage (Chrome, Slack, Windows) and every GIF (made from that master) showed midtones about 9 % darker: sRGB 137 became 125, exactly sRGB → linear → 709 OETF.
2. **Two lossy generations.** Master (~5 Mbps H.264) then a quality-0.6 re-encode: each pass adds error.
3. **Saving cost a full re-encode**, ~150 ms per second of video for MP4/HEVC, and the GIF's sequential `Differ` ran at ~9.5 ms per 1280×720 frame (60 % of GIF time), with parallel encodes blocking it in batches.

It also found that stopping removed the recording output before stopping the stream, which on macOS 26.6 interrupts the stream and often leaves an unfinalized MP4 (fixed in 1.5.1).

**The engine now:** an `SCStreamOutput` feeds every new frame (status `.complete`; idle frames skipped, so files keep a variable frame rate) to three hardware encoders through `AVAssetWriter`, each tagged 709 primaries/matrix with the **IEC sRGB transfer**, so the encoder only converts RGB→YCbCr and never touches the tone curve:

| File | Codec, quality | Role |
|---|---|---|
| `master` | H.264 High, 0.65 | the MP4 deliverable; the card plays it |
| `hevc` | HEVC, 0.6 (only with a hardware HEVC encoder) | the HEVC deliverable |
| `source` | H.264, 0.9 | near-lossless input for GIF and any re-encode |

Saving MP4/HEVC is a move. With Mac sound and microphone (two tracks), saving mixes the audio and copies the video untouched (~10 ms per second). Files are closed by Toma's own writers at the moment of the stop, so a still screen at the end keeps its length and no system callback is awaited. Three live encoders cost about 7 % of one core on an M4 and dropped no frames even with six.

**Why these numbers.** At quality 1.0 PSNR tops out at 31.8 dB on coloured text: that is the 4:2:0 chroma limit, which only 4:4:4 (poorly supported by players) would lift. H.264 0.65 reaches 31.0 dB at a twelfth of the size, so more bits buy almost nothing. The GIF source is separate because compression noise reads as change: from a 0.9 source GIFs were 27 % smaller and better than from the 0.65 deliverable.

**GIF:** `Differ` is SIMD (eight pixels per step), split across cores by rows, reuses its buffers and updates the reference in place (it used to copy 3.7 MB per frame through copy-on-write): 0.64 ms per frame, 14× faster, verified byte-identical against the old one on 950 frames. Frames at native size are a vImage channel swap of the decoded buffer instead of a Core Image render. Encodes run in a sliding window that overlaps the sequential stage. When GIF is the suggested format, `prepare` starts it while the card is up, and a save that adopts it halfway keeps its progress ring.

**Results** (M4, 1280×720, 60 fps; before → after):

| | Worst case (6 s, everything moving) | Typical (10 s, editor and UI) |
|---|---|---|
| Save MP4 | 909 ms → 1 ms | 1276 ms → 2 ms |
| Save HEVC | 976 ms → 1 ms | 1564 ms → 1 ms |
| Save GIF (sharp) | 2143 ms → 508 ms | 1986 ms → 384 ms |
| MP4 PSNR / SSIM | 29.43 / 0.9932 → 30.75 / 0.9966 | 29.71 / 0.9935 → 31.36 / 0.9968 |
| HEVC PSNR / SSIM | 28.97 / 0.9885 → 30.35 / 0.9942 | 29.31 / 0.9896 → 31.00 / 0.9949 |
| GIF size | 20.5 MB → 18.2 MB | 5.25 MB → 3.53 MB |

MP4 files are about 8 % larger on calm content (quality 0.65 instead of 0.6): the saved generation was spent on quality. **Remaining floor:** MP4/HEVC saves are now bounded by a file move; the GIF is bounded by per-frame palette and LZW work, which is already parallel.

## Revision 1.6.1: every Apple silicon Mac

1.6.0 encoded three files at once (MP4, HEVC, near-lossless GIF source). Measured on an M4 with
screen content that changes every frame (the worst case: a page scrolling):

- **The media engine is shared and finite.** It sustains about 500 Mpx/s in total, whatever the
  codec: one 1080p stream runs at ~225 fps, three together at 75 fps; at 2560 × 1664 three
  together reach only 39 fps, and at 4K a single stream has no headroom left. Earlier chips have
  less, and video calls use the same engine.
- **ScreenCaptureKit hides the overload.** The encoders accept frames and queue them, holding their
  capture buffers; once all 8 are held, ScreenCaptureKit skips frames before Toma sees them. No
  writer ever refuses a frame, so refusals alone never signal anything.
- **H.264 has hardware only up to 4096 px per side.** Past that, VideoToolbox switches to software
  without saying so, and the software encoder rejects `AVVideoQualityKey` with an Objective-C
  exception: 1.6.0 crashed on any recording wider than 4096 px (full width on a 24" iMac, a Studio
  Display or a Pro Display XDR). HEVC has hardware up to 8K.

So the engine now budgets the media engine and adapts to the Mac it runs on:

1. **Capture fits 4096 × 4096** (ScreenCaptureKit scales); every file stays on hardware, and
   `canApply` guards each writer so a rejected setting is an error, never a crash.
2. **The extras (HEVC, GIF source) are encoded live only up to 1.6 Mpx** per frame (3 × 60 × 1.6 =
   288 Mpx/s, inside the slowest chip's budget). Larger recordings encode only the MP4 live and
   derive HEVC and GIF from it on save, as 1.5 did.
3. **Backpressure is measured, not assumed.** Each frame, the engine counts how many of
   ScreenCaptureKit's buffers are still held (`IOSurfaceIsInUse`): 1 with headroom, 6–8 when
   saturated. Three strained frames within a second drop the extras; if the MP4 alone is still
   strained a second later, capture goes to a steady 30 fps.

Simulating a slower Mac by keeping part of the M4's media engine busy with other encodes:

| Load from other encodes | 1280 × 720, three files | 2560 × 1440, MP4 only |
|---|---|---|
| none | 57 fps, extras kept | 57 fps |
| ~255 Mpx/s (half the engine) | 57 fps, extras kept | 57 fps |
| ~380 Mpx/s, 1680 × 940 | extras dropped, 57 fps | |
| ~510 Mpx/s | extras dropped, steady 30 fps | steady 30 fps |
| ~765 Mpx/s | | steady 30 fps |

Before the backpressure signal, the ~510 Mpx/s case gave 46 fps with 50–68 missing frames in 6 s.
No false positives without load. Deriving HEVC from a 5 s 2560 × 1440 MP4 takes 2.3 s; the GIF
1.5 s. GIF encoding also caps its in-flight frames at ~256 MB, for 8 GB Macs.

## Tradeoffs accepted

- We accept one extra step after every recording (the card) in exchange for never asking anything before recording, and for choosing the format after seeing the clip. Doing nothing still saves the file, so the extra step costs no action.
- We accept H.264 over HEVC (larger files) in exchange for MP4s that play everywhere: Slack, the web, Windows, old iPhones.
- We accept that a region cannot span two displays in exchange for one stream, one clock and no compositing. The drag is clamped to the display where it began.
- We accept GIF numbers that the user cannot change in exchange for a default that is always right and no settings UI.
- We accept the Carbon `RegisterEventHotKey` API (old, but supported) in exchange for a global shortcut that needs no Accessibility permission and does not leak the keystroke.
- We accept that a crash mid-recording loses that recording in exchange for not writing partial files where the user can see them.
- We accept a non-configurable shortcut, ⌥⇧⌘4. Leaving out a settings window is deliberate, not an oversight.

## Alternatives considered

- **Choose the format before recording (a persisted menu setting, or a modifier when releasing the drag).** It is simpler to build: there is no card, and the file appears the moment you stop. But it moves the choice to the moment the user knows least, and it hides it in a menu or a modifier nobody discovers. GIF users would need a settings trip, and switching per clip would be awkward. Its interface is shallower for the user but more expensive to use, so it lost.
- **A capture pipeline with SCStreamOutput and AVAssetWriter, plus a live GIF encoder per format.** This gives full control over frames, but it puts frame handling, timing and two encoders on the capture path, and the recording would branch by format. SCRecordingOutput plus one derived export hides more behind less. It loses unless SCRecordingOutput proves unable to honour `sourceRect` and scale (see risks).
- **A floating control bar like ⇧⌘5 (record and stop buttons, format and options next to the region).** It is familiar, but it is a second interface for what the hotkey and the menu bar already do, and it is exactly the clutter the request rules out. It was rejected on the "solo haga eso" principle.
- **Separate modules for each stage (Selector → Capturer → Encoder → Saver → Notifier).** This is temporal decomposition: the region and file representations would cross four boundaries. Grouping by knowledge (coordinates, ScreenCaptureKit, the library) gives fewer and deeper modules.

## Open questions and risks

- Does **SCRecordingOutput** honour `sourceRect` together with an explicit `width`/`height` at native Retina pixels on macOS 26? This needs a first spike. If it does not, Recording switches internally to AVAssetWriter, and its public surface stays the same.
- Does an **ad-hoc signature** keep the Screen Recording grant across rebuilds? TCC matches the code signature. If every `build.sh` run re-prompts, should we sign with a stable self-signed identity?
- Is **⌥⇧⌘4** free on the user's machine? Some apps (for example CleanShot) take nearby chords. If registration fails, should Toma say so in the menu or stay quiet?
- Should the card support **drag-out** (drag the thumbnail into Slack or Mail, like screenshots)? It is the most-loved part of the screenshot thumbnail. It needs an `NSFilePromiseProvider` that runs `Library.save` in the highlighted format. It is cut for now; the user should decide.
- Should a hotkey press **while the card is up** save with the suggested format and start a new selection at once? Right now that press is ignored for up to 5 s.
- **Long GIFs** (a 2-minute GIF at 960 px is huge). Should we warn, cap the length, or lower the fps above N seconds? Or is "the user chose GIF" enough?
- Should the recording include **cursor clicks** (`showsMouseClicks`, macOS 15+)? It is cheap and helps tutorials, but it is one more decision.

## Next implementation step

Implement `ScreenRegion(dragged:on:)` and `Recording.start/stop/clip` as a spike that records a hard-coded rectangle on a Retina display to MP4. This proves `sourceRect`, pixel sizing and self-exclusion with SCRecordingOutput before any UI is built on top.

## Agent capture and cursor effects

The [CLI and MCP tools](agents.md) run in the same executable. Each invocation has a private
scratch directory, so launching the menu app cannot delete a recording that another process
is writing. Both entry points validate the same display-local rectangle. A preview uses one
pixel per point. The movie uses the display scale and the usual hardware limit. Agent
requests never change the menu's preferred format or cursor options.

The menu keeps its choice of format after recording. Agents know their target extension
up front, so an MP4 needs just the master. HEVC and GIF keep only the relevant extra
encoder when the Mac has capacity.

In a local comparison on an M4, each build recorded the same scrolling text at 1280 × 720
with native cursor, no sound and no effects. We timed the capture engine from start through
writer completion, with a two-second recording interval. Each figure is the median of
three runs after one warm-up, normalized by recorded duration.

| Cost per second of recording | 1.7.0 engine at 6a0daa6 | MP4 requested in advance |
|---|---:|---:|
| Process CPU time | 138 ms | 58 ms |
| Combined size of all finalized temporary files | 791 kB | 196 kB |
| MP4 frames refused by the writer | 0 | 0 |

These are short local measurements of the engine. File size here includes the auxiliary
encodes. The quality setting of the delivered MP4 stays the same. The separate
[GIF benchmark](../scripts/bench-gif.swift) measures only GIF frame encoding.

When the cursor is hidden or native, the capture surface goes straight to the encoders.
Effects capture a clean image and composite a standard arrow on a separate pooled surface.
A timer on the capture queue can render movement, clicks and idle fade on a still desktop.
It skips unchanged images. Clicks use the mouse-down location so the ring stays on the
target. The last image is repeated once near the stop time if the screen has been still,
so players that ignore empty edits keep the full duration.
