import AppKit

/// Text metadata comes from Window Server and Accessibility, without capturing any pixels.
struct DesktopContext: Encodable {
    let frame: String
    let display: CGDirectDisplayID
    let displays: [Display]
    let frontmost: String?
    let cursor: Screen.Position?
    let focusedDisplay: CGDirectDisplayID?
    let controlsApp: String?
    let windows: [Window]
    let accessibility, screenRecording: Bool
    let controls: [Control]
    let truncated: Bool

    struct Window: Encodable {
        let display: CGDirectDisplayID
        let app: String
        let title: String?
        let x, y: Int?

        init?(app: String, title: String?, bounds: CGRect, on screen: Screen, selected: CGDirectDisplayID) {
            guard let center = screen.center(of: bounds) else { return nil }
            display = screen.display
            self.app = String(app.prefix(64))
            self.title = DesktopContext.compact(title, limit: 110)
            // Window discovery spans displays. Only this observation's display can take input.
            x = screen.display == selected ? center.x : nil
            y = screen.display == selected ? center.y : nil
        }
    }

    struct Control: Encodable, Hashable {
        let role: String
        let label: String?
        let x, y: Int
        let focused, disabled, selected: Bool?

        init?(role: String, subrole: String?, label: String?, bounds: CGRect, on screen: Screen,
              focused: Bool, disabled: Bool, selected: Bool) {
            guard !Self.isSecure(role: role, subrole: subrole),
                  let center = screen.center(of: bounds) else { return nil }
            self.role = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
            self.label = DesktopContext.compact(label, limit: 96)
            x = center.x
            y = center.y
            self.focused = focused ? true : nil
            self.disabled = disabled ? true : nil
            self.selected = selected ? true : nil
        }

        static func isSecure(role: String, subrole: String?) -> Bool {
            role == "AXSecureTextField" || subrole == "AXSecureTextField"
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
        frame = screen.frame
        display = screen.display
        displays = status.displays
        frontmost = NSWorkspace.shared.frontmostApplication?.localizedName
        cursor = CGEvent(source: nil).flatMap { screen.position($0.location) }
        accessibility = status.accessibility
        screenRecording = status.screenRecording

        let screens = try status.displays.map {
            try Screen(display: $0.id, bounds: CGDisplayBounds($0.id), application: screen.application)
        }
        if let focus = Accessibility.focusedWindow(screen.application) {
            focusedDisplay = screens.first { $0.bounds.contains(CGPoint(x: focus.midX, y: focus.midY)) }?.display
        } else {
            focusedDisplay = nil
        }
        let entries = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                 kCGNullWindowID) as? [[String: Any]] ?? []
        var windows: [Window] = []
        var target: (pid: pid_t, bounds: CGRect, app: String)?
        var clipped = false
        for entry in entries {
            guard entry[kCGWindowLayer as String] as? Int == 0,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let app = entry[kCGWindowOwnerName as String] as? String,
                  let dictionary = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dictionary),
                  bounds.width > 10, bounds.height > 10,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            if target == nil, bounds.intersects(screen.bounds) { target = (pid, bounds, app) }
            let title = entry[kCGWindowName as String] as? String
            guard Self.matches(query, app, title) else { continue }
            for device in screens {
                guard windows.count < 20 else {
                    clipped = true
                    break
                }
                if let window = Window(app: app, title: title, bounds: bounds, on: device, selected: screen.display) {
                    windows.append(window)
                }
            }
        }
        self.windows = windows
        controlsApp = target?.app
        if status.accessibility, let target {
            let inspection = Accessibility.inspect(application: target.pid, window: target.bounds, screen: screen, query: query)
            controls = inspection.controls
            truncated = clipped || inspection.truncated
        } else {
            controls = []
            truncated = clipped
        }
    }
}
