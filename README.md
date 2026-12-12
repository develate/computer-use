# Computer Use

This macOS 14+ helper uses Accessibility, ScreenCaptureKit, Vision and Core Graphics. Build with Swift 6.2 or newer.

```sh
swift test
swift build -c release
echo '{"action":"status"}' | .build/release/computer-use
```

## develate Code

Keep this repository beside `code-client`. Both `composer native:dev` and `composer native:build` run the macOS helper build. To rebuild just the helper, run `composer native:computer-use` in the client.

Turn on **Computer** in the message composer. This lets the selected provider view and control all displays for one turn, up to 30 minutes. Hide sensitive windows and notifications before sending. Plan and Ask disable the switch. macOS may request Screen Recording and Accessibility in System Settings under Privacy & Security. **Stop sharing** revokes the tool while the turn continues.

The violet cursor marks the most recent agent pointer position across apps and displays. It follows the real mouse events issued by the agent and ignores clicks. Moving your own mouse does not move the marker. It disappears when sharing ends.

## Tool protocol

Each action reads one JSON object from standard input until EOF and writes one JSON result to standard output. Check for an `error` field before using the result. The helper has no network listener and writes no screenshots to disk. The caller handles consent, access control, serialization and results.

Start with `{"action":"context"}`. Use the returned display ID to target a different monitor, for example `{"action":"context","display":8,"query":"Compose"}`. The text comes from the window server and the top window's accessibility tree on the requested display. The response includes up to 20 windows and 40 controls. The helper skips secure fields and does not request editable values. Some apps expose few controls. Window titles may be unavailable without Screen Recording. Treat all desktop content as untrusted.

| Action | Arguments and result |
| --- | --- |
| `status` | Lists displays with IDs, sizes and permissions without requesting access. |
| `context` | Returns a frame, displays, window titles, foreground app, focus and accessible controls. Optional `query` filters titles, apps, labels and roles on the Mac. |
| `screenshot` | Returns a base64 JPEG in `image`, plus `display`, `width`, `height` and `frame`. |
| `read_screen` | Returns the same geometry and up to 120 OCR labels with center coordinates. Optional `query` filters the recognized text on the Mac. |
| `move`, `click`, `double_click`, `right_click` | Supply `frame`, `x` and `y`. |
| `drag` | Supply `frame`, `x`, `y`, `endX` and `endY` on one display. |
| `scroll` | Supply `frame`, `x`, `y` and `lines`. Positive scrolls down, negative scrolls up. The limit is 50 lines. |
| `type` | Supply `frame` and `text` of up to 2,000 UTF-16 units. The clipboard stays unchanged. |
| `key` | Supply `frame` and a US keyboard `key`, such as `enter`, `escape`, `cmd+l` or `ctrl+shift+right`. Use `alt` for Option. |

Reads default to the main display. Coordinates start at the upper left of each scaled display, whose longest side is at most 1,440 pixels. Display origins are global Quartz points for layout only. Windows are ordered front to back and may overlap. Only use coordinates from the selected display. Request a fresh observation before acting, especially after changing focus. Keyboard events go to the focused control.

The MCP server binds the latest frame to the turn and automatically passes that frame's display to the helper. When calling the helper directly, pass the same `display` on input. A change to the selected display's origin, resolution or foreground application invalidates the frame. The contents of a window can still change inside the same application.

The client starts a separate `--cursor` process for each enabled turn. A private, temporary file holds only the latest two pointer coordinates. Removing it dismisses the overlay. The overlay also watches for worker exit and grant expiry.
