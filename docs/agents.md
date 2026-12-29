# Recording with a local agent

Toma includes a command-line interface and an MCP server over standard input and output.
Both run on the Mac that owns the display. They work with the menu app open or closed.
Use the executable inside a build that has these commands. Run `./build.sh` from the
repository root to build it locally.

## Try it in Terminal

From the repository root, this example uses a fresh directory, captures a preview of a
640 × 360 point rectangle and records the same rectangle for five seconds.

```sh
TOMA="$PWD/Toma.app/Contents/MacOS/Toma"
OUT="$(mktemp -d)"
"$TOMA" displays
"$TOMA" preview --region 40,60,640,360 --output "$OUT/area.png"
"$TOMA" record --region 40,60,640,360 --duration 5 --output "$OUT/demo.mp4" \
  --cursor on --smooth on --motion-blur on --highlight-clicks on --cursor-scale 1.5
open "$OUT"
```

If `screenAccess` is false, run `"$TOMA" request-access` from the host that will launch
the recording, allow Screen Recording in System Settings, and relaunch that host.
The terminal, agent host and menu app may have separate permissions. Run `"$TOMA" --help` for all options.

- `displays` returns the display IDs, primary display, sizes in points and backing scales. It does not capture an image.
- `preview` saves a cursor-free PNG. Inspect it to choose the crop. Each preview pixel represents one point. If the preview itself was cropped, add its top-left offset to any new crop coordinates.
- `record` prints a JSON line with `state: recording` after the first frame is accepted. Wait for this event before starting the action. The final JSON line contains `state: saved`, the absolute path and duration in seconds. Failures return a nonzero exit code and an `error` field. If export fails after capture, look for a temporary `recoveryMP4` path.
- Omit `--duration` to record until a click on the menu-bar stop button, Ctrl-C or SIGTERM. Keep the process alive until it prints the final result. Force-quitting can leave an unfinished capture.
- Use `--display ID` to select a specific display. Omit it for the primary display. Omit `--region` for that entire display.
- Use `--region window:200,120` or MCP `"region":"window:200,120"` to fit the crop to the frontmost window at that point in a display preview. Toma resolves the point once per command and clips the rectangle to the chosen display. If no eligible window covers the point, the command fails. The area stays fixed during recording. Moving or covering the window can expose other content.
- `--region x,y,width,height` uses whole points from the display's top left. The rectangle must fit one display and be at least 8 × 8 points. Toma rounds odd pixel dimensions down for encoding. The response includes the effective rectangle and video dimensions. A 640 × 360 point crop on a 2× Retina display produces 1280 × 720 video. Video dimensions are capped at 4096 pixels per side. GIF uses the app's GIF size preference.
- Choose a new filename in an existing folder. Use `.mp4` for H.264, `.mov` for HEVC, or `.gif` for GIF. Audio defaults to off. `--audio system` adds Mac sound to a video. Microphone capture stays in the interactive app.

## Connect an MCP client

For a build installed in Applications, use this stdio configuration. For a development
build, replace the command with the absolute path printed by `echo "$TOMA"` above.
There is no network listener or background service to launch.

```json
{
  "mcpServers": {
    "toma": {
      "command": "/Applications/Toma.app/Contents/MacOS/Toma",
      "args": ["mcp"]
    }
  }
}
```

Use a trusted client and review the requested area before sharing it. Toma gives
preview pixels to the client, which may forward them to its model provider.
Recording tools return a local file path. Toma never uploads the video.
The red outline and menu-bar stop button stay visible during agent recordings.
The interactive confirmation and review windows are skipped for agent commands.

| Tool | Example arguments | Result |
|---|---|---|
| `toma_displays` | `{}` | Display list and permission state |
| `toma_preview` | `{"display":1}` | Dimensions and inline PNG. Substitute the actual display ID. |
| `toma_start` | `{"display":1,"region":"40,60,640,360","output":"/tmp/toma-demo.mp4","cursor":true,"smooth":true,"motion_blur":true,"duration":30}` | Returns once the stream is live |
| `toma_status` | `{}` | Idle, recording with elapsed time, saving, saved or failed |
| `toma_stop` | `{}` | Waits for export and returns the final result |

Start, status and stop belong to the same stdio connection. Each connection owns one
recording at a time. Closing stdin stops and saves an active recording. The MCP default
is a five-minute automatic stop. Both interfaces accept durations from 0.1 to 86400 seconds.
MCP requires an absolute output path. Use a fresh path for each recording.

## Cursor

Agent overrides apply to one recording. Omitted values follow the saved menu settings.
To force the native pointer, turn the effects off and use scale 1. With effects, Toma
draws the standard macOS arrow in the video. The actual pointer remains unchanged.

| Terminal | MCP | Effect |
|---|---|---|
| `--cursor on/off` | `cursor` | Show or hide the pointer and all pointer effects |
| `--smooth on/off` | `smooth` | Smooth movement and align the pointer with the click target |
| `--motion-blur on/off` | `motion_blur` | Blur along the pointer's path during fast movement |
| `--highlight-clicks on/off` | `highlight_clicks` | Draw a brief ring for left and right clicks |
| `--hide-when-idle on/off` | `hide_when_idle` | Fade out after two seconds without activity |
| `--cursor-scale 1/1.5/2` | `cursor_scale` | Enlarge the arrow |

For each option pass one value. MCP uses booleans and a numeric scale.
