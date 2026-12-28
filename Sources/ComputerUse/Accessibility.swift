import AppKit

enum Accessibility {
    private static let roles: Set<String> = [
        "AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXTextField", "AXTextArea",
        "AXComboBox", "AXPopUpButton", "AXSlider", "AXSwitch", "AXTab", "AXMenuButton",
        "AXDisclosureTriangle", "AXStaticText", "AXHeading", "AXMenuItem", "AXCell", "AXRow",
    ]

    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    static func label(of element: AXUIElement, role: String) -> String? {
        // Never fetch editable values, selected text or clipboard content. Static text shows its value
        // on screen, and that value is what changes, such as a calculator's result.
        var names = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute]
        if role == "AXStaticText" { names.insert(kAXValueAttribute, at: 0) }
        for name in names {
            if let value = attribute(element, name) as? String, !value.isEmpty { return value }
        }
        return nil
    }

    static func bounds(of element: AXUIElement) -> CGRect? {
        guard let position = attribute(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
        return CGRect(origin: point, size: dimensions)
    }

    static func focusedWindow(_ application: pid_t) -> CGRect? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(application)
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.1)
        guard let window = attribute(app, kAXFocusedWindowAttribute),
              CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        return bounds(of: window as! AXUIElement)
    }

    // AX identifies windows by their geometry. Never guess between overlapping
    // documents of the same size, even if one of them currently has app focus.
    static func uniqueWindow(in app: AXUIElement, matching rect: CGRect) -> AXUIElement? {
        guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement], windows.count <= 24 else {
            return nil
        }
        let matches = windows.filter { sameFrame(bounds(of: $0), rect) }
        return matches.count == 1 ? matches.first : nil
    }

    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias CreateElement = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    private static let getWindow = WindowList.symbol("_AXUIElementGetWindow", as: GetWindow.self)
    private static let createElement = WindowList.symbol("_AXUIElementCreateWithRemoteToken", as: CreateElement.self)

    static func windowID(of element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard let getWindow, getWindow(element, &id) == .success, id != 0 else { return nil }
        return id
    }

    /// The accessibility window for a Window Server entry. IDs tell apart windows of equal size and stay
    /// valid while the user moves one. Geometry is the fallback when macOS reports no IDs.
    static func window(_ entry: WindowEntry) -> AXUIElement? {
        let app = AXUIElementCreateApplication(entry.pid)
        let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        if let match = windows.first(where: { windowID(of: $0) == entry.id }) { return match }
        // Window Server lists a sheet as a window of its own. The app only reports it inside its parent.
        for window in windows.prefix(24) {
            if let match = sheets(of: window).first(where: { windowID(of: $0.element) == entry.id }) { return match.element }
        }
        if windows.contains(where: { windowID(of: $0) != nil }) || windows.isEmpty, let match = remoteWindow(entry) { return match }
        return windows.contains { windowID(of: $0) != nil } ? nil : uniqueWindow(in: app, matching: entry.bounds)
    }

    static func children(of element: AXUIElement, limit: Int) -> [AXUIElement] {
        var children: CFArray?
        guard AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, limit, &children) == .success else {
            return []
        }
        return children as? [AXUIElement] ?? []
    }

    static func pid(of element: AXUIElement) -> pid_t {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return pid
    }

    /// Whether the entry is a sheet or has one attached.
    static func hasSheetGroup(_ entry: WindowEntry) -> Bool {
        guard AXIsProcessTrusted(), let window = window(entry) else { return false }
        return attribute(window, kAXRoleAttribute) as? String == kAXSheetRole || !sheets(of: window).isEmpty
    }

    /// Sheets stacked on a window, front one last, with their child indices from the window.
    static func sheets(of window: AXUIElement) -> [(element: AXUIElement, path: [Int])] {
        var result: [(element: AXUIElement, path: [Int])] = []
        while result.count < 4 {
            let nodes = children(of: result.last?.element ?? window, limit: 64)
            guard let index = nodes.firstIndex(where: { attribute($0, kAXRoleAttribute) as? String == kAXSheetRole }) else { break }
            result.append((nodes[index], (result.last?.path ?? []) + [index]))
        }
        return result
    }

    /// Apps leave windows on other Spaces out of their window list. Their elements still answer when
    /// addressed directly, so try the app's first element numbers for a short time.
    private static func remoteWindow(_ entry: WindowEntry) -> AXUIElement? {
        guard let createElement, getWindow != nil else { return nil }
        let deadline = ContinuousClock.now + .milliseconds(250)
        var token = Data(count: 20)
        token.replaceSubrange(0..<4, with: withUnsafeBytes(of: entry.pid) { Data($0) })
        token.replaceSubrange(8..<12, with: withUnsafeBytes(of: Int32(0x636f_636f)) { Data($0) })
        for number in UInt64(0)..<2000 where ContinuousClock.now < deadline {
            token.replaceSubrange(12..<20, with: withUnsafeBytes(of: number) { Data($0) })
            guard let element = createElement(token as CFData)?.takeRetainedValue(), windowID(of: element) == entry.id,
                  attribute(element, kAXRoleAttribute) as? String == kAXWindowRole else { continue }
            return element
        }
        return nil
    }

    /// Whether the app would hand keystrokes to this window or to a sheet attached to it.
    static func hasKeyboard(_ entry: WindowEntry) -> Bool {
        guard let focus = attribute(AXUIElementCreateApplication(entry.pid), kAXFocusedWindowAttribute),
              CFGetTypeID(focus) == AXUIElementGetTypeID() else { return false }
        let window = focus as! AXUIElement
        let id = windowID(of: window)
        // Without IDs, two windows of the same size cannot be told apart. Never guess between them.
        if id == nil, uniqueWindow(in: AXUIElementCreateApplication(entry.pid), matching: entry.bounds) == nil { return false }
        if entry.matches(id: id, bounds: bounds(of: window)) { return true }
        // A sheet can carry another one, such as Go to Folder in a save dialog.
        var current = window
        for _ in 0..<4 {
            guard attribute(current, kAXRoleAttribute) as? String == kAXSheetRole,
                  let parent = attribute(current, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return false }
            current = parent as! AXUIElement
            if windowID(of: current) == entry.id { return true }
        }
        return false
    }

    /// Point the app's keyboard focus at the window without activating the app or raising the window.
    @MainActor static func focus(_ entry: WindowEntry) throws {
        guard AXIsProcessTrusted() else {
            throw Failure("Allow Accessibility in System Settings → Privacy & Security, then retry.")
        }
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.2)
        if hasKeyboard(entry) { return }
        ComputerUse.pump(for: 0)
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier != entry.pid else {
            throw Failure("The user is working in another window of this app, so its keyboard focus stays there. "
                + "Use press, or type with an element id.")
        }
        if let window = window(entry) {
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            if wait(for: 0.4, until: { hasKeyboard(entry) }) { return }
        }
        throw Failure("The app did not move keyboard focus to the selected window. Use press, or type with an element id.")
    }

    @MainActor static func wait(for seconds: TimeInterval, until condition: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while !condition() {
            guard Date() < deadline else { return false }
            ComputerUse.pump(for: 0.02)
        }
        return true
    }

    /// Child indices from `root` to `element`, so a later process can find the same control again.
    private static func path(of element: AXUIElement, in root: AXUIElement) -> [Int]? {
        var indices: [Int] = []
        var current = element
        for _ in 0..<64 {
            if current == root { return indices.reversed() }
            guard let parent = attribute(current, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                return nil
            }
            let node = parent as! AXUIElement
            var children: CFArray?
            guard AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, 256, &children) == .success,
                  let index = (children as? [AXUIElement])?.firstIndex(of: current) else { return nil }
            indices.append(index)
            current = node
        }
        return nil
    }

    /// Keep a slow app or a large web page from spending the whole tool timeout.
    static func inspect(_ target: WindowEntry, screen: Screen, query: String?)
        -> (controls: [DesktopContext.Control], truncated: Bool) {
        let deadline = ContinuousClock.now + .milliseconds(850)
        let app = AXUIElementCreateApplication(target.pid)
        let window = target.bounds
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.08)
        guard let root = Self.window(target) else { return ([], false) }

        var controls: [DesktopContext.Control] = []
        var queue: [(element: AXUIElement, path: [Int]?)] = [(root, [])]
        // A sheet blocks what is behind it, so its controls come first.
        if let sheet = sheets(of: root).last { queue.insert((sheet.element, sheet.path), at: 0) }
        if let focus = attribute(app, kAXFocusedUIElementAttribute),
           CFGetTypeID(focus) == AXUIElementGetTypeID() {
            let element = focus as! AXUIElement
            if let path = path(of: element, in: root) {
                queue.insert((element, path), at: 0)
            }
        }
        var visited = Set<AXUIElement>()
        var index = 0
        var clipped = false
        while index < queue.count, controls.count < 40, ContinuousClock.now < deadline {
            let (element, path) = queue[index]
            index += 1
            guard visited.insert(element).inserted else { continue }
            guard let role = attribute(element, kAXRoleAttribute) as? String else { continue }
            let subrole = attribute(element, kAXSubroleAttribute) as? String
            guard !DesktopContext.Control.isSecure(role: role, subrole: subrole),
                  attribute(element, "AXHidden") as? Bool != true else { continue }

            if roles.contains(role), let rect = bounds(of: element), rect.intersects(window), rect.intersects(screen.bounds) {
                let label = label(of: element, role: role)
                let focused = attribute(element, kAXFocusedAttribute) as? Bool == true
                if DesktopContext.matches(query, label, role),
                   (label != nil || focused || role == "AXTextField" || role == "AXTextArea"),
                   let control = DesktopContext.Control(
                       role: role, subrole: subrole, label: label, bounds: rect.intersection(window), on: screen,
                       focused: focused, disabled: attribute(element, kAXEnabledAttribute) as? Bool == false,
                       selected: attribute(element, kAXSelectedAttribute) as? Bool == true,
                       path: path.flatMap(ControlRef.path)
                   ), !controls.contains(control) {
                    controls.append(control)
                }
            }

            // Fetch only a bounded prefix. Some document views have thousands of children.
            let room = 350 - queue.count
            if room == 0 {
                clipped = true
                continue
            }
            var children: CFArray?
            if AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, min(64, room), &children) == .success,
               let nodes = children as? [AXUIElement] {
                queue.append(contentsOf: nodes.enumerated().map { offset, node in (node, path.map { $0 + [offset] }) })
                if nodes.count == min(64, room) { clipped = true }
            }
        }
        return (controls, clipped || index < queue.count)
    }
}
