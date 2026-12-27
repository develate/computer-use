import AppKit

/// The selected window stays the same even if other apps move in front of it.
struct ControlState: Encodable {
    let frame: String
    let windowId: CGWindowID?
    let display: CGDirectDisplayID
    let frontmost: String?
    let controlsApp: String?
    /// Window that owns the controls. The caller keeps it to address controls by id.
    let scope: Scope?
    let controls: [DesktopContext.Control]
    let truncated: Bool
    /// True while the user hid or minimized the window or works in another Space. Controls still respond.
    let hidden: Bool?

    struct Scope: Encodable, Equatable {
        let windowId: CGWindowID
        let pid: Int32
        let window: [Int]

        init(_ entry: WindowEntry) {
            windowId = entry.id
            pid = entry.pid
            window = [Int(entry.bounds.minX), Int(entry.bounds.minY), Int(entry.bounds.width), Int(entry.bounds.height)]
        }
    }

    @MainActor init(screen: Screen, query: String? = nil) {
        frame = screen.frame
        display = screen.display
        frontmost = NSWorkspace.shared.frontmostApplication?.localizedName
        let target = screen.target
        windowId = target?.id
        controlsApp = target?.app
        scope = target.map(Scope.init)
        hidden = target?.onScreen == false ? true : nil
        if AXIsProcessTrusted(), let target {
            let inspection = Accessibility.inspect(target, screen: screen, query: query)
            controls = inspection.controls
            truncated = inspection.truncated
        } else {
            controls = []
            truncated = false
        }
    }
}

/// Text metadata comes from Window Server and Accessibility, without capturing any pixels.
struct DesktopContext: Encodable {
    let frame: String
    let windowId: CGWindowID?
    let display: CGDirectDisplayID
    let displays: [Display]
    let frontmost: String?
    let cursor: Screen.Position?
    let focusedDisplay: CGDirectDisplayID?
    let controlsApp: String?
    let scope: ControlState.Scope?
    let windows: [Window]
    /// Reported only when missing, so a working setup costs no tokens.
    let accessibility, screenRecording: Bool?
    let controls: [Control]
    let truncated: Bool
    let hidden: Bool?

    struct Window: Encodable {
        let windowId: CGWindowID
        let display: CGDirectDisplayID
        let app: String
        let title: String?
        let x, y: Int?
        /// Hidden, minimized or on another Space. It can still be selected.
        let hidden: Bool?

        init?(windowId: CGWindowID, app: String, title: String?, bounds: CGRect, on screen: Screen, selected: CGDirectDisplayID,
              hidden: Bool = false) {
            guard let center = screen.center(of: bounds) else { return nil }
            display = screen.display
            self.windowId = windowId
            self.app = String(app.prefix(64))
            self.title = DesktopContext.compact(title, limit: 110)
            // Window discovery spans displays. Only this observation's display can take input.
            x = screen.display == selected && !hidden ? center.x : nil
            y = screen.display == selected && !hidden ? center.y : nil
            self.hidden = hidden ? true : nil
        }
    }

    struct Control: Encodable, Hashable {
        let role: String
        let label: String?
        let x, y: Int
        let focused, disabled, selected: Bool?
        /// Child indices from the window root. The caller replaces it with a short id.
        let path: String?

        init?(role: String, subrole: String?, label: String?, bounds: CGRect, on screen: Screen,
              focused: Bool, disabled: Bool, selected: Bool, path: String? = nil) {
            guard !Self.isSecure(role: role, subrole: subrole),
                  let center = screen.center(of: bounds) else { return nil }
            self.role = Self.displayRole(role)
            self.label = DesktopContext.compact(label, limit: 96)
            x = center.x
            y = center.y
            self.focused = focused ? true : nil
            self.disabled = disabled ? true : nil
            self.selected = selected ? true : nil
            self.path = path
        }

        static func isSecure(role: String, subrole: String?) -> Bool {
            role == "AXSecureTextField" || subrole == "AXSecureTextField"
        }

        static func displayRole(_ role: String) -> String {
            role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
        }
    }

    static func compact(_ value: String?, limit: Int) -> String? {
        guard let value else { return nil }
        let text = value.prefix(limit).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return text.isEmpty ? nil : text
    }

    static func matches(_ query: String?, _ fields: String?...) -> Bool {
        guard let query, !query.isEmpty else { return true }
        return fields.contains { $0?.localizedStandardContains(query) == true }
    }

    @MainActor init(screen: Screen, query: String?) throws {
        let status = try DesktopStatus()
        displays = status.displays
        cursor = CursorChannel.position().flatMap(screen.position)
        accessibility = status.accessibility ? nil : false
        screenRecording = status.screenRecording ? nil : false

        let screens = try status.displays.map {
            try Screen(display: $0.id, bounds: CGDisplayBounds($0.id), application: screen.application)
        }
        if let front = NSWorkspace.shared.frontmostApplication, let focus = Accessibility.focusedWindow(front.processIdentifier) {
            focusedDisplay = screens.first { $0.bounds.contains(CGPoint(x: focus.midX, y: focus.midY)) }?.display
        } else {
            focusedDisplay = nil
        }
        let entries = WindowList.onScreen() + WindowList.offScreen()
        var windows: [Window] = []
        var clipped = false
        for entry in entries where Self.matches(query, entry.app, entry.title) {
            for device in screens {
                guard windows.count < 20 else {
                    clipped = true
                    break
                }
                if let window = Window(windowId: entry.id, app: entry.app, title: entry.title, bounds: entry.bounds, on: device,
                                       selected: screen.display, hidden: !entry.onScreen) {
                    windows.append(window)
                }
            }
        }
        self.windows = windows

        let state = ControlState(screen: screen, query: query)
        frame = state.frame
        windowId = state.windowId
        display = state.display
        frontmost = state.frontmost
        controlsApp = state.controlsApp
        scope = state.scope
        controls = state.controls
        hidden = state.hidden
        truncated = clipped || state.truncated
    }
}
