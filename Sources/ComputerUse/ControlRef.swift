import ApplicationServices
import Foundation

/// A control reported by an earlier observation. The caller stores it and hands it back to press it.
/// The helper follows the path again and accepts only a control with the same role and label.
struct ControlRef: Codable, Equatable {
    /// Process that owns the window.
    let pid: Int32
    /// Global Quartz bounds of the window root: x, y, width, height.
    let window: [Int]
    /// Child indices from the window root, for example "0.3.12".
    let path: String
    /// Role as reported in controls, for example "Button".
    let role: String
    let label: String?
    var windowId: CGWindowID? = nil
    /// Where the control was, in the observation's local coordinates. Breaks ties between equal labels.
    var x: Int? = nil
    var y: Int? = nil

    func validate() throws {
        guard pid > 0, window.count == 4, window[2] > 0, window[3] > 0, !role.isEmpty, (try? indices()) != nil else {
            throw Failure("Use an element id from the latest result.")
        }
    }

    func belongs(to target: WindowEntry) -> Bool {
        pid == target.pid && target.matches(id: windowId, bounds: bounds)
    }

    var bounds: CGRect {
        CGRect(x: window[0], y: window[1], width: window[2], height: window[3])
    }

    func indices() throws -> [Int] {
        let parts = path.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...64).contains(parts.count) else { throw Failure("Use an element id from the latest result.") }
        return try parts.map {
            guard $0.count <= 5, let index = Int($0), index >= 0 else {
                throw Failure("Use an element id from the latest result.")
            }
            return index
        }
    }

    static func path(_ indices: [Int]) -> String? {
        indices.isEmpty ? nil : indices.map(String.init).joined(separator: ".")
    }
}

extension Accessibility {
    /// Follow the stored path, or find the same control elsewhere in its window when siblings shifted.
    static func resolve(_ element: ControlRef, in window: WindowEntry, near point: CGPoint? = nil) throws -> AXUIElement {
        try element.validate()
        guard AXIsProcessTrusted() else {
            throw Failure("Allow Accessibility in System Settings → Privacy & Security, then retry.")
        }
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.2)
        guard let root = Self.window(window) else {
            throw Failure("Cannot identify the control's window. Inspect again.")
        }
        var node: AXUIElement? = root
        for index in try element.indices() {
            var children: CFArray?
            guard let parent = node,
                  AXUIElementCopyAttributeValues(parent, kAXChildrenAttribute as CFString, index, 1, &children) == .success else {
                node = nil
                break
            }
            node = (children as? [AXUIElement])?.first
        }
        if let node, matches(node, element) { return node }
        if let found = search(root, for: element, near: point) { return found }
        throw Failure("The element is gone or changed. Use an id from the latest result.")
    }

    private static func matches(_ node: AXUIElement, _ element: ControlRef) -> Bool {
        guard let role = attribute(node, kAXRoleAttribute) as? String,
              !DesktopContext.Control.isSecure(role: role, subrole: attribute(node, kAXSubroleAttribute) as? String) else {
            return false
        }
        return DesktopContext.Control.displayRole(role) == element.role
            && DesktopContext.compact(label(of: node, role: role), limit: 96) == element.label
    }

    /// Bounded search of the window. With several equal controls, the one nearest the old position wins.
    private static func search(_ root: AXUIElement, for element: ControlRef, near point: CGPoint?) -> AXUIElement? {
        let deadline = ContinuousClock.now + .milliseconds(600)
        var queue = [root]
        var index = 0
        var best: (node: AXUIElement, distance: CGFloat)?
        while index < queue.count, queue.count < 600, ContinuousClock.now < deadline {
            let node = queue[index]
            index += 1
            if index > 1, matches(node, element) {
                let distance = point.flatMap { origin in
                    bounds(of: node).map { hypot($0.midX - origin.x, $0.midY - origin.y) }
                } ?? 0
                if best == nil || distance < best!.distance { best = (node, distance) }
                if point == nil { break }
            }
            var children: CFArray?
            if AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, 64, &children) == .success,
               let nodes = children as? [AXUIElement] {
                queue.append(contentsOf: nodes)
            }
        }
        return best?.node
    }

    /// Find the control in the window's current place and check that it can be used.
    @MainActor private static func locate(_ element: ControlRef, on screen: Screen)
        throws -> (node: AXUIElement, center: CGPoint, window: WindowEntry) {
        let live = try screen.liveTarget(anySize: true)
        guard let observed = screen.target, element.belongs(to: observed) else {
            throw Failure("The control belongs to another window. Inspect the target again.")
        }
        let point = (try? screen.point(element.x, element.y)).map { screen.carry($0, to: live) }
        let node = try resolve(element, in: live, near: point)
        guard let rect = bounds(of: node)?.intersection(live.bounds), !rect.isEmpty else {
            throw Failure("The element is outside the visible part of its window. Scroll to it and inspect again.")
        }
        guard attribute(node, kAXEnabledAttribute) as? Bool != false else {
            throw Failure("The element is disabled.")
        }
        return (node, CGPoint(x: rect.midX, y: rect.midY), live)
    }

    /// Press through Accessibility when the control supports it, otherwise click its center.
    @MainActor static func press(_ element: ControlRef, on screen: Screen) throws {
        let (node, center, live) = try locate(element, on: screen)
        var names: CFArray?
        let pressable = AXUIElementCopyActionNames(node, &names) == .success
            && (names as? [String])?.contains(kAXPressAction) == true
        guard pressable else {
            let current = try Screen(display: screen.display, bounds: screen.bounds, application: 0, target: live)
            try Input.click(center, right: false, count: 1).post(on: current)
            return
        }
        // Keep the violet pointer truthful even though no mouse event is posted.
        try show(center, in: live)
        let result = AXUIElementPerformAction(node, kAXPressAction as CFString)
        // A control that opens a menu or modal answers only after it closes. The press did arrive.
        guard result == .success || result == .cannotComplete else {
            throw Failure("The app did not accept the press. Click the element's coordinates instead.")
        }
    }

    @MainActor private static func show(_ point: CGPoint, in window: WindowEntry) throws {
        let cursor = try CursorChannel.openForWriting()
        defer { try? cursor?.close() }
        // A pointer over whatever covers a hidden window would only mislead the user.
        if window.onScreen { try CursorChannel.publish(point, to: cursor) }
    }

    /// Type into a control. Keystrokes when the window can take them, otherwise insert the text through
    /// Accessibility, which leaves the user's focus alone even in another window of the same app.
    @MainActor static func enter(_ text: String, into element: ControlRef, on screen: Screen) throws {
        let (node, center, live) = try locate(element, on: screen)
        try show(center, in: live)
        if let panel = FilePanel.find(in: live) { return try panel.type(text, into: node, on: screen) }
        if (try? focus(live)) != nil {
            if attribute(node, kAXFocusedAttribute) as? Bool != true {
                AXUIElementSetAttributeValue(node, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                // Focusing a field can select its text, which the first keystroke would replace.
                if wait(for: 0.3, until: { attribute(node, kAXFocusedAttribute) as? Bool == true }) { moveToEnd(node) }
            }
            if attribute(node, kAXFocusedAttribute) as? Bool == true {
                try Input.type(text).post(on: screen)
                return
            }
        }
        guard insert(text, into: node) else {
            throw Failure("The control did not accept text. Click it first, then type without an element.")
        }
    }

    private static func moveToEnd(_ node: AXUIElement) {
        guard let count = attribute(node, kAXNumberOfCharactersAttribute) as? Int else { return }
        select(CFRange(location: count, length: 0), in: node)
    }

    static func selectAll(_ node: AXUIElement) {
        guard let count = attribute(node, kAXNumberOfCharactersAttribute) as? Int else { return }
        select(CFRange(location: 0, length: count), in: node)
    }

    private static func selectionLength(_ node: AXUIElement) -> Int? {
        guard let value = attribute(node, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range.length : nil
    }

    private static func select(_ selection: CFRange, in node: AXUIElement) {
        var range = selection
        guard let value = AXValueCreate(.cfRange, &range) else { return }
        AXUIElementSetAttributeValue(node, kAXSelectedTextRangeAttribute as CFString, value)
    }

    /// Reports success only when the length changed, so a silently ignored insert is not taken for typing.
    /// Without `atEnd` the text replaces the selection, as typing does.
    @MainActor static func insert(_ text: String, into node: AXUIElement, atEnd: Bool = true) -> Bool {
        guard let before = attribute(node, kAXNumberOfCharactersAttribute) as? Int else { return false }
        // Replacing a selection with text of the same length leaves the length as it was.
        let sameLength = !atEnd && selectionLength(node) == text.utf16.count
        let changed = { sameLength || attribute(node, kAXNumberOfCharactersAttribute) as? Int != before }
        if atEnd { moveToEnd(node) }
        if AXUIElementSetAttributeValue(node, kAXSelectedTextAttribute as CFString, text as CFString) == .success,
           wait(for: 0.3, until: changed) { return true }
        // Replacing the whole value equals typing only while the field is empty.
        return before == 0 && AXUIElementSetAttributeValue(node, kAXValueAttribute as CFString, text as CFString) == .success
            && wait(for: 0.3, until: changed)
    }

    static func sameFrame(_ rect: CGRect?, _ other: CGRect) -> Bool {
        guard let rect else { return false }
        return abs(rect.minX - other.minX) < 3 && abs(rect.minY - other.minY) < 3
            && abs(rect.width - other.width) < 3 && abs(rect.height - other.height) < 3
    }
}
