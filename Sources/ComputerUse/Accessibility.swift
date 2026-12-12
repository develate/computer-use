import ApplicationServices
import Foundation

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

    static func keyboardWindow(_ application: pid_t) -> CGRect? {
        guard let rect = focusedWindow(application),
              uniqueWindow(in: AXUIElementCreateApplication(application), matching: rect) != nil else { return nil }
        return rect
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
    static func inspect(application: pid_t, window: CGRect, screen: Screen, query: String?)
        -> (controls: [DesktopContext.Control], truncated: Bool) {
        let deadline = ContinuousClock.now + .milliseconds(850)
        let app = AXUIElementCreateApplication(application)
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.08)
        guard let root = uniqueWindow(in: app, matching: window) else { return ([], false) }

        var controls: [DesktopContext.Control] = []
        var queue: [(element: AXUIElement, path: [Int]?)] = [(root, [])]
        if application == screen.application, let focus = attribute(app, kAXFocusedUIElementAttribute),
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
