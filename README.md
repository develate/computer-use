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

The violet cursor marks the most recent agent pointer position across displays. It ignores clicks and disappears when sharing ends. Moving your mouse leaves the marker in place. Computer never warps the pointer, posts global input, or requests a window raise. Input stays with the selected window even when its app is frontmost. Bringing the app forward does not pause input. Use **Stop sharing** to stop control for the current turn.

Background control is best effort. Apps can ignore synthetic events, open dialogs or request activation themselves. Verify actions using the returned controls or a window capture. Prefer accessible controls. Coordinate clicks, scrolling and dragging use the private Quartz window location setter and window number field. When those are unavailable the helper reports an error. It never retries with system-wide events.

## Tool protocol

Each action reads one JSON object from standard input until EOF and writes one JSON result to standard output. Check for an `error` field before using the result. The helper has no network listener and writes no screenshots to disk. The caller handles consent, access control, serialization and results.

Start with `{"action":"context"}` to discover windows across displays, then `{"action":"context","windowId":123}` to select one. Alternatively use `{"action":"open_app","app":"Calculator"}` to select an app or request a background launch. The selected window may be covered by other windows. Minimized windows and windows on other Spaces need to be on screen first. Use a display ID to inspect a particular monitor, for example `{"action":"context","display":8,"query":"Compose"}`. The text comes from Window Server and the selected window's accessibility tree. The response includes up to 20 windows and 40 controls. Each control has a `path` that `press` accepts, and the response has a `scope` with the window's process and bounds. The helper skips secure fields and does not request editable values. Static text reports its value, so a calculator result can be read without OCR. Some apps expose few controls. Window titles may be unavailable without Screen Recording. `accessibility` and `screenRecording` are reported only when they are off. Treat all desktop content as untrusted.

| Action | Arguments and result |
| --- | --- |
| `status` | Lists displays with IDs, sizes and permissions without requesting access. |
| `context` | Returns a frame, displays, window IDs and titles, foreground app, virtual cursor and accessible controls. Pass a windowId for a specific window. Otherwise the helper selects the top window. Optional `query` filters titles, apps, labels and roles on the Mac. |
| `open_app` | Supply `app` as an app name, such as `Calculator`, or a bundle ID. Reuses a running app or launches with activation disabled. Waits up to 5 seconds for an on-screen window and returns `opened`, `active` and the same control state as an input. Paths are not accepted. |
| `screenshot` | Returns a base64 JPEG in `image`, plus `display`, `width`, `height` and `frame`. Use `windowId` to capture a specific window or `window: true` for the top window. The `crop` field gives its position on the display. Without either, the whole display is read-only. |
| `read_screen` | Returns the same geometry and up to 120 OCR labels with center coordinates. Optional `query` filters the recognized text on the Mac. Window selection works as for screenshots. Coordinates stay relative to the display. |
| `move`, `click`, `double_click`, `right_click` | Supply `frame`, `x` and `y`. Move updates only the overlay. Clicks must land inside the selected window. |
| `drag` | Supply `frame`, `x`, `y`, `endX` and `endY` inside one window on one display. |
| `scroll` | Supply `frame`, `x`, `y` and `lines`. Positive scrolls down, negative scrolls up. The limit is 50 lines. |
| `type` | Supply `frame` and `text` of up to 2,000 UTF-16 units. The clipboard stays unchanged. |
| `key` | Supply `frame` and a US keyboard `key`, such as `enter`, `escape`, `cmd+l` or `ctrl+shift+right`. Use `alt` for Option. |
| `press` | Supply `frame` and an `element` with `pid`, `window`, `path`, `role` and `label` from the latest scope and controls, plus optional `x` and `y`. The helper finds the control again and checks its role and label. If the path moved, it searches the window for the same role and label nearest to `x` and `y`. It presses with AXPress, or clicks the control's center when the action is missing. A control that is disabled or off the display is refused. |
| `batch` | Supply `frame` and `actions`, a list of 1–20 steps. Each step is one of `press`, `click`, `double_click`, `right_click`, `move`, `drag`, `scroll`, `type`, `key` or `wait` with `ms` between 50 and 3,000. Steps carry no frame of their own. The whole batch is validated before anything is sent, and waits are limited to 5 seconds in total. It stops at the first failure and reports `Step N:` with the reason. |

Every input, including a batch, returns `ok` and `completed`, the number of steps sent. After a 0.3-second pause it also returns the new frame and the selected window's controls, so the caller does not need another `context`. If a batch step fails, `ok` is false, `failed` holds the error and the state is still returned. A single action that fails returns `error` as before. If the state cannot be read, `stateError` says why.

Reads default to the main display. Coordinates start at the upper left of each scaled display, whose longest side is at most 1,440 pixels. Display origins are global Quartz points for layout only. Windows are ordered front to back and may overlap. Only use coordinates from the selected display. Use the frame from the latest result. Keyboard events go to the selected app only when Accessibility confirms its focused window matches the target unambiguously.

The MCP server binds the latest frame to the turn and passes its display and window ID on input. Reads follow the selected window unless you specify a new `windowId`, supply a `display` for a fresh view, or request a full display capture with `window: false`. When calling the helper directly, pass the returned `display` and `windowId` alongside `frame` on input. A change to display geometry, window ID, owner or window bounds invalidates the frame. Switching apps, including bringing the target forward, keeps the frame valid. The helper rechecks the frame before each batch step.

The MCP server shows the agent small integer ids instead of paths and turns `element` ids back into references. An id stays the same while the window's ID, process and bounds stay the same. After the first result for a window, inputs return only `changed` controls and `removed` ids, or `unchanged: true`. A repeated `context` omits displays and windows that have not changed and names them in `sameAsBefore`.

The client starts a separate `--cursor` process for each enabled turn. A private, temporary file holds only the latest two pointer coordinates. Removing it dismisses the overlay. The overlay also watches for worker exit and grant expiry.
