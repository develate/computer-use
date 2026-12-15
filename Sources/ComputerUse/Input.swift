import CoreGraphics
import Foundation

enum Input: Equatable {
    case click(CGPoint, right: Bool, count: Int)
    case move(CGPoint)
    case drag(CGPoint, CGPoint)
    case scroll(CGPoint, Int32)
    case type(String)
    case key(Shortcut)

    // AppKit needs both a window number (Quartz field 51) and a top-left, window-local
    // position. The latter setter is private. Resolve it at runtime and fail closed
    // if unavailable, leaving AXPress and the virtual cursor independent of it.
    private typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void
    private static let setWindowLocation = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation")
        .map { unsafeBitCast($0, to: SetWindowLocation.self) }

    private static func route(_ event: CGEvent, to target: WindowEntry) throws {
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(target.pid))
        guard event.type != .keyDown, event.type != .keyUp else { return }
        guard let setLocation = setWindowLocation, let windowNumber = CGEventField(rawValue: 51) else {
            throw Failure("Window-specific pointer input is unavailable. Use press on an accessible control.")
        }
        let id = Int64(target.id)
        event.setIntegerValueField(windowNumber, value: id)
        guard event.getIntegerValueField(windowNumber) == id else {
            throw Failure("Could not address the selected window. Use press on an accessible control.")
        }
        if event.type != .scrollWheel {
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: id)
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: id)
        }
        setLocation(event, CGPoint(x: event.location.x - target.bounds.minX, y: event.location.y - target.bounds.minY))
    }

    // Build the whole gesture before posting, including matching button/key ups.
    func events(for target: WindowEntry? = nil) throws -> [(event: CGEvent, delay: TimeInterval)] {
        var result: [(CGEvent, TimeInterval)] = []
        func append(_ event: CGEvent?, flags: CGEventFlags = [], delay: TimeInterval = 0) throws {
            guard let event else { throw Failure("Could not create an input event.") }
            event.flags = flags
            if let target { try Self.route(event, to: target) }
            result.append((event, delay))
        }
        func mouse(_ type: CGEventType, _ point: CGPoint, right: Bool = false,
                   clicks: Int64 = 0, delay: TimeInterval = 0) throws {
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point,
                                mouseButton: right ? .right : .left)
            event?.setIntegerValueField(.mouseEventClickState, value: clicks)
            try append(event, delay: delay)
        }

        switch self {
        case .move(let point):
            try mouse(.mouseMoved, point)
        case .click(let point, let right, let count):
            try mouse(.mouseMoved, point)
            for click in 1...count {
                try mouse(right ? .rightMouseDown : .leftMouseDown, point, right: right, clicks: Int64(click), delay: 0.02)
                try mouse(right ? .rightMouseUp : .leftMouseUp, point, right: right, clicks: Int64(click), delay: 0.04)
            }
        case .drag(let start, let end):
            try mouse(.mouseMoved, start)
            try mouse(.leftMouseDown, start, clicks: 1, delay: 0.08)
            for step in 1...20 {
                let t = CGFloat(step) / 20
                let point = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
                try mouse(.leftMouseDragged, point, delay: 0.012)
            }
            try mouse(.leftMouseUp, end, clicks: 1)
        case .scroll(let point, let lines):
            try mouse(.mouseMoved, point)
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                wheel1: -lines, wheel2: 0, wheel3: 0)
            event?.location = point
            try append(event)
        case .key(let shortcut):
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: shortcut.code, keyDown: down)
                try append(event, flags: shortcut.flags, delay: 0.025)
            }
        case .type(let text):
            // Quartz accepts at most 20 UTF-16 units per event. Never split a surrogate pair.
            var chunk: [UniChar] = []
            func flush() throws {
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                    event?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    try append(event, delay: 0.004)
                }
                chunk.removeAll(keepingCapacity: true)
            }
            for scalar in text.unicodeScalars {
                if chunk.count + scalar.utf16.count > 20 { try flush() }
                chunk.append(contentsOf: scalar.utf16)
            }
            if !chunk.isEmpty { try flush() }
        }
        return result
    }

    @MainActor func post(on screen: Screen) throws {
        let cursor = try CursorChannel.openForWriting()
        defer { try? cursor?.close() }
        if case .move(let point) = self {
            try CursorChannel.publish(point, to: cursor)
            return
        }

        let target = try screen.checkedTarget()
        let events = try events(for: target)
        guard CGPreflightPostEventAccess() else {
            _ = CGRequestPostEventAccess()
            throw Failure("Allow Accessibility in System Settings → Privacy & Security, then retry.")
        }
        for (event, delay) in events {
            // Validate each new press, but always release a button or key already down.
            switch event.type {
            case .keyDown:
                try screen.checkKeyboardTarget(Accessibility.keyboardWindow(target.pid))
                _ = try screen.checkedTarget()
            case .leftMouseDown, .rightMouseDown, .scrollWheel:
                _ = try screen.checkedTarget()
            case .mouseMoved:
                try CursorChannel.publish(event.location, to: cursor)
                continue
            case .leftMouseDragged:
                do {
                    _ = try screen.checkedTarget()
                } catch {
                    // End an interrupted drag here instead of dragging through the remaining path.
                    event.type = .leftMouseUp
                    event.postToPid(target.pid)
                    throw error
                }
                try? CursorChannel.publish(event.location, to: cursor)
            default:
                break
            }
            event.postToPid(target.pid)
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        }
    }
}
