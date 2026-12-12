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
        pid == target.pid && (windowId == nil || windowId == target.id) && Accessibility.sameFrame(bounds, target.bounds)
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
    static func resolve(_ element: ControlRef, near point: CGPoint? = nil) throws -> AXUIElement {
        try element.validate()
        guard AXIsProcessTrusted() else {
            throw Failure("Allow Accessibility in System Settings → Privacy & Security, then retry.")
        }
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.2)
        let app = AXUIElementCreateApplication(element.pid)
        guard let root = uniqueWindow(in: app, matching: element.bounds) else {
            throw Failure("Cannot uniquely identify the control's window. Inspect again.")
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

    /// Press through Accessibility when the control supports it, otherwise click its center.
    @MainActor static func press(_ element: ControlRef, on screen: Screen) throws {
        let target = try screen.checkedTarget()
        guard element.belongs(to: target) else {
            throw Failure("The control belongs to another window. Inspect the target again.")
        }
        let node = try resolve(element, near: try? screen.point(element.x, element.y))
        guard let rect = bounds(of: node)?.intersection(target.bounds).intersection(screen.bounds), !rect.isEmpty else {
            throw Failure("The element is not on the frame's display. Inspect its display first.")
        }
        guard attribute(node, kAXEnabledAttribute) as? Bool != false else {
            throw Failure("The element is disabled.")
        }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var names: CFArray?
        let pressable = AXUIElementCopyActionNames(node, &names) == .success
            && (names as? [String])?.contains(kAXPressAction) == true
        guard pressable else {
            try Input.click(center, right: false, count: 1).post(on: screen)
            return
        }
        // Keep the violet pointer truthful even though no mouse event is posted.
        let cursor = try CursorChannel.openForWriting()
        defer { try? cursor?.close() }
        try CursorChannel.publish(center, to: cursor)
        _ = try screen.checkedTarget()
        guard AXUIElementPerformAction(node, kAXPressAction as CFString) == .success else {
            throw Failure("The app did not accept the press. Click the element's coordinates instead.")
        }
    }

    static func sameFrame(_ rect: CGRect?, _ other: CGRect) -> Bool {
        guard let rect else { return false }
        return abs(rect.minX - other.minX) < 3 && abs(rect.minY - other.minY) < 3
            && abs(rect.width - other.width) < 3 && abs(rect.height - other.height) < 3
    }
}
