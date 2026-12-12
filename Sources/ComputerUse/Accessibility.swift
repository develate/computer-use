import ApplicationServices
import Foundation

enum Accessibility {
    private static let roles: Set<String> = [
        "AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXTextField", "AXTextArea",
        "AXComboBox", "AXPopUpButton", "AXSlider", "AXSwitch", "AXTab", "AXMenuButton",
        "AXDisclosureTriangle", "AXStaticText", "AXHeading", "AXMenuItem", "AXCell", "AXRow",
    ]

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func label(of element: AXUIElement, role: String) -> String? {
        // Never fetch editable values, selected text or clipboard content.
        var names = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute]
        if role == "AXStaticText" { names.append(kAXValueAttribute) }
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

    /// Keep a slow app or a large web page from spending the whole tool timeout.
    static func inspect(application: pid_t, window: CGRect, screen: Screen, query: String?)
        -> (controls: [DesktopContext.Control], truncated: Bool) {
        let deadline = ContinuousClock.now + .milliseconds(850)
        let app = AXUIElementCreateApplication(application)
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.08)
        guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement],
              let root = windows.prefix(24).first(where: {
                  guard ContinuousClock.now < deadline, let rect = bounds(of: $0) else { return false }
                  return abs(rect.minX - window.minX) < 3 && abs(rect.minY - window.minY) < 3
                      && abs(rect.width - window.width) < 3 && abs(rect.height - window.height) < 3
              }) else { return ([], false) }

        var controls: [DesktopContext.Control] = []
        var queue = [root]
        if application == screen.application, let focus = attribute(app, kAXFocusedUIElementAttribute),
           CFGetTypeID(focus) == AXUIElementGetTypeID() {
            queue.insert(focus as! AXUIElement, at: 0)
        }
        var visited = Set<AXUIElement>()
        var index = 0
        var clipped = false
        while index < queue.count, controls.count < 40, ContinuousClock.now < deadline {
            let element = queue[index]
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
                       selected: attribute(element, kAXSelectedAttribute) as? Bool == true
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
                queue.append(contentsOf: nodes)
                if nodes.count == min(64, room) { clipped = true }
            }
        }
        return (controls, clipped || index < queue.count)
    }
}
