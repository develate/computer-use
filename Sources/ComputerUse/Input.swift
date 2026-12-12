import CoreGraphics
import Foundation

enum Input: Equatable {
    case click(CGPoint, right: Bool, count: Int)
    case move(CGPoint)
    case drag(CGPoint, CGPoint)
    case scroll(CGPoint, Int32)
    case type(String)
    case key(Shortcut)

    // Build the whole gesture before posting, including matching button/key ups.
    func events() throws -> [(event: CGEvent, delay: TimeInterval)] {
        var result: [(CGEvent, TimeInterval)] = []
        func append(_ event: CGEvent?, delay: TimeInterval = 0) throws {
            guard let event else { throw Failure("Could not create an input event.") }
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
            try mouse(.mouseMoved, point, delay: 0.03)
            for click in 1...count {
                try mouse(right ? .rightMouseDown : .leftMouseDown, point, right: right, clicks: Int64(click), delay: 0.02)
                try mouse(right ? .rightMouseUp : .leftMouseUp, point, right: right, clicks: Int64(click), delay: 0.04)
            }
        case .drag(let start, let end):
            try mouse(.mouseMoved, start, delay: 0.03)
            try mouse(.leftMouseDown, start, clicks: 1, delay: 0.08)
            for step in 1...20 {
                let t = CGFloat(step) / 20
                let point = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
                try mouse(.leftMouseDragged, point, delay: 0.012)
            }
            try mouse(.leftMouseUp, end, clicks: 1)
        case .scroll(let point, let lines):
            try mouse(.mouseMoved, point, delay: 0.05)
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                wheel1: -lines, wheel2: 0, wheel3: 0)
            event?.location = point
            try append(event)
        case .key(let shortcut):
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: shortcut.code, keyDown: down)
                event?.flags = shortcut.flags
                try append(event, delay: 0.025)
            }
        case .type(let text):
            // Quartz accepts at most 20 UTF-16 units per event. Never split a surrogate pair.
            var chunk: [UniChar] = []
            func flush() throws {
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                    event?.flags = []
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
        let events = try events()
        guard CGPreflightPostEventAccess() else {
            _ = CGRequestPostEventAccess()
            throw Failure("Allow Accessibility in System Settings → Privacy & Security, then retry.")
        }
        if events.first?.event.type == .keyDown {
            try screen.checkKeyboardTarget(Accessibility.focusedWindow(screen.application))
        }
        let cursor = try CursorChannel.openForWriting()
        defer { try? cursor?.close() }
        for (event, delay) in events {
            // Check each chunk of text, but always release a key already pressed.
            if event.type == .keyDown, try Screen.current(screen.display) != screen {
                throw Failure("The foreground app changed. Check the screen before continuing.")
            }
            if event.type == .mouseMoved {
                try CursorChannel.publish(event.location, to: cursor)
            } else if event.type == .leftMouseDragged {
                // A failed overlay update must never prevent a matching mouse-up.
                try? CursorChannel.publish(event.location, to: cursor)
            }
            event.post(tap: .cghidEventTap)
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        }
    }
}
