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
    private static let setWindowLocation = WindowList.symbol("CGEventSetWindowLocation", as: SetWindowLocation.self)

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

    var points: [CGPoint] {
        switch self {
        case .click(let point, _, _), .move(let point), .scroll(let point, _): [point]
        case .drag(let start, let end): [start, end]
        case .type, .key: []
        }
    }

    /// The same gesture with every point converted.
    func mapped(_ convert: (CGPoint) -> CGPoint) -> Input {
        switch self {
        case .click(let point, let right, let count): .click(convert(point), right: right, count: count)
        case .move(let point): .move(convert(point))
        case .drag(let start, let end): .drag(convert(start), convert(end))
        case .scroll(let point, let lines): .scroll(convert(point), lines)
        case .type, .key: self
        }
    }

    static func requireAccess() throws {
        guard CGPreflightPostEventAccess() else {
            _ = CGRequestPostEventAccess()
            throw Failure("Allow Accessibility in System Settings → Privacy & Security, then retry.")
        }
    }

    /// Hand input for an open or save dialog to the process that draws it. False when it is meant for the app.
    @MainActor private func postToFilePanel(on screen: Screen, cursor: FileHandle?) throws -> Bool {
        let live = try screen.liveTarget(anySize: points.isEmpty)
        guard let panel = FilePanel.find(in: live) else { return false }
        switch self {
        case .type(let text):
            try panel.type(text, on: screen)
        case .key(let key):
            try panel.press(key, on: screen)
        default:
            let input = mapped { screen.carry($0, to: live) }
            guard panel.contains(input) else { return false }
            if live.onScreen, let point = input.points.last { try CursorChannel.publish(point, to: cursor) }
            try panel.point(input)
        }
        return true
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
            let live = screen.target == nil ? nil : try screen.liveTarget()
            try CursorChannel.publish(live.map { screen.carry(point, to: $0) } ?? point, to: cursor)
            return
        }

        guard let target = screen.target else { return _ = try screen.liveTarget() }
        let events = try events(for: target)
        try Self.requireAccess()
        if try postToFilePanel(on: screen, cursor: cursor) { return }
        var live = target
        var typed = 0
        for (event, delay) in events {
            // Validate each new press, but always release a button or key already down.
            switch event.type {
            case .keyDown:
                do {
                    try Accessibility.focus(screen.liveTarget(anySize: true))
                } catch let failure as Failure where typed > 0 {
                    // Typing the whole text again would repeat what already arrived.
                    throw Failure("\(failure.error) Only the first \(typed) UTF-16 units were typed.")
                }
            case .leftMouseDown, .rightMouseDown, .scrollWheel:
                live = try screen.liveTarget()
            case .mouseMoved:
                live = try screen.liveTarget()
                if live.onScreen { try CursorChannel.publish(screen.carry(event.location, to: live), to: cursor) }
                continue
            case .leftMouseDragged:
                do {
                    live = try screen.liveTarget()
                } catch {
                    // End an interrupted drag here instead of dragging through the remaining path.
                    event.type = .leftMouseUp
                    event.postToPid(target.pid)
                    throw error
                }
                if live.onScreen { try? CursorChannel.publish(screen.carry(event.location, to: live), to: cursor) }
            default:
                break
            }
            if event.type != .keyDown, event.type != .keyUp, live.bounds.origin != target.bounds.origin {
                event.location = screen.carry(event.location, to: live)
                try Self.route(event, to: live)
            }
            event.postToPid(target.pid)
            if event.type == .keyUp, case .type = self {
                var length = 0
                event.keyboardGetUnicodeString(maxStringLength: 0, actualStringLength: &length, unicodeString: nil)
                typed += length
            }
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        }
    }
}
