import AppKit

/// An application window from Window Server.
struct WindowEntry: Equatable {
    let id: CGWindowID
    let pid: pid_t
    let app: String
    let title: String?
    let bounds: CGRect
    /// False when its app is hidden, or it is minimized or on another Space.
    var onScreen = true

    /// Match by window ID when Accessibility reports one, otherwise by geometry.
    func matches(id other: CGWindowID?, bounds rect: CGRect?) -> Bool {
        other.map { $0 == id } ?? Accessibility.sameFrame(rect, bounds)
    }

    func sameSize(as other: WindowEntry) -> Bool {
        abs(bounds.width - other.bounds.width) < 1 && abs(bounds.height - other.bounds.height) < 1
    }
}

enum WindowList {
    /// Visible windows, front to back.
    static func onScreen() -> [WindowEntry] {
        entries(list([.optionOnScreenOnly, .excludeDesktopElements]))
    }

    /// One window by ID, including when the user hid it, minimized it or switched to another Space.
    static func find(_ id: CGWindowID) -> WindowEntry? {
        // Window lists relative to an ID leave hidden windows out. A description by ID does not.
        var value = UnsafeRawPointer(bitPattern: UInt(id))
        guard value != nil, let ids = CFArrayCreate(nil, &value, 1, nil) else { return nil }
        return entries(CGWindowListCreateDescriptionFromArray(ids)).first { $0.id == id }
    }

    /// Titled windows of regular apps that are open but not visible right now.
    static func offScreen() -> [WindowEntry] {
        entries(list([.optionAll, .excludeDesktopElements])).filter { entry in
            !entry.onScreen && entry.title?.isEmpty == false && entry.bounds.width >= 100 && entry.bounds.height >= 100
                && NSRunningApplication(processIdentifier: entry.pid)?.activationPolicy == .regular && isOpen(entry.id)
        }
    }

    private static func list(_ options: CGWindowListOption) -> CFArray? {
        CGWindowListCopyWindowInfo(options, kCGNullWindowID)
    }

    private static func entries(_ descriptions: CFArray?) -> [WindowEntry] {
        (descriptions as? [[String: Any]] ?? []).compactMap { entry in
            guard entry[kCGWindowLayer as String] as? Int == 0,
                  let id = entry[kCGWindowNumber as String] as? CGWindowID, id != 0,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let app = entry[kCGWindowOwnerName as String] as? String,
                  let dictionary = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dictionary),
                  bounds.width > 10, bounds.height > 10,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { return nil }
            return WindowEntry(id: id, pid: pid, app: app, title: entry[kCGWindowName as String] as? String, bounds: bounds,
                               onScreen: entry[kCGWindowIsOnscreen as String] as? Bool ?? false)
        }
    }

    // Apps keep closed windows around, and Window Server still lists them. Only open windows belong
    // to a Space. The lookup is private, so list every candidate if it is missing.
    private typealias Connection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private static let connection = symbol("CGSMainConnectionID", as: Connection.self)
    private static let copySpaces = symbol("CGSCopySpacesForWindows", as: CopySpaces.self)

    private static func isOpen(_ id: CGWindowID) -> Bool {
        guard let connection, let copySpaces else { return true }
        let spaces = copySpaces(connection(), 7, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() as? [Any]
        return spaces?.isEmpty == false
    }

    /// Resolve a private function at runtime, so a macOS update can only make it unavailable.
    static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }
    }
}

/// Gives the foreground back when an action made its target app activate itself.
@MainActor struct Foreground {
    private let previous = NSWorkspace.shared.frontmostApplication
    private let started = ProcessInfo.processInfo.systemUptime

    /// Only undo a switch the user did not make. Clicking or pressing a modifier, as in Command-Tab, counts as theirs.
    nonisolated static func wasTaken(from previous: pid_t?, to current: pid_t?, by target: pid_t,
                                     sinceUserSwitch: TimeInterval, elapsed: TimeInterval) -> Bool {
        guard let previous, previous != target, current == target else { return false }
        return sinceUserSwitch > elapsed
    }

    func giveBack(from target: pid_t) {
        let sinceUserSwitch = [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown, .flagsChanged]
            .map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
        guard let previous, !previous.isTerminated,
              Self.wasTaken(from: previous.processIdentifier, to: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                            by: target, sinceUserSwitch: sinceUserSwitch,
                            elapsed: ProcessInfo.processInfo.systemUptime - started) else { return }
        // A background helper may not activate apps itself. Accessibility may.
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(previous.processIdentifier),
                                     kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    /// Wait for the app to react, returning the foreground as soon as it is taken.
    func settle(_ seconds: TimeInterval, target: pid_t?) {
        let deadline = Date(timeIntervalSinceNow: seconds)
        repeat {
            ComputerUse.pump(for: 0.05)
            if let target { giveBack(from: target) }
        } while Date() < deadline
    }
}
