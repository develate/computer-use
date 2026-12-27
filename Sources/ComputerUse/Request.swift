import CoreGraphics
import Foundation

struct Failure: Error, Encodable, Equatable {
    let error: String
    init(_ error: String) { self.error = error }
}

struct Screen: Equatable {
    let display: CGDirectDisplayID
    let bounds: CGRect
    let application: Int32
    let target: WindowEntry?
    let width: Int
    let height: Int

    init(display: CGDirectDisplayID, bounds: CGRect, application: Int32, target: WindowEntry? = nil) throws {
        guard bounds.width > 0, bounds.height > 0 else {
            throw Failure("No active display was found.")
        }
        self.display = display
        self.bounds = bounds
        self.application = target?.pid ?? application
        self.target = target
        let scale = min(1, 1440 / max(bounds.width, bounds.height))
        width = max(1, Int((bounds.width * scale).rounded()))
        height = max(1, Int((bounds.height * scale).rounded()))
    }

    // Titles and stacking order may change without invalidating the coordinates.
    var frame: String {
        let base = "\(display)-\(Int(bounds.minX)),\(Int(bounds.minY))-\(Int(bounds.width))x\(Int(bounds.height))-\(application)"
        guard let target else { return base }
        let rect = target.bounds
        return "\(base)-\(target.id)-\(rect.minX),\(rect.minY),\(rect.width),\(rect.height)"
    }

    /// The geometry an earlier result described. Coordinates are read against it, so the user can move
    /// the window, or unplug its display, between an observation and the input that follows.
    static func observed(_ frame: String?) throws -> Screen {
        let stale = Failure("Capture the screen again and use its frame.")
        guard let frame, frame.count <= 200, let match = frame.wholeMatch(
            of: /(\d+)-(-?\d+),(-?\d+)-(\d+)x(\d+)-(\d+)(?:-(\d+)-(-?[\d.]+),(-?[\d.]+),([\d.]+),([\d.]+))?/
        )?.output, let display = CGDirectDisplayID(match.1), let pid = pid_t(match.6),
              let x = Double(match.2), let y = Double(match.3), let width = Double(match.4), let height = Double(match.5) else {
            throw stale
        }
        var target: WindowEntry?
        if let id = match.7 {
            guard let id = CGWindowID(id), let left = match.8.flatMap({ Double($0) }), let top = match.9.flatMap({ Double($0) }),
                  let across = match.10.flatMap({ Double($0) }), let down = match.11.flatMap({ Double($0) }) else { throw stale }
            target = WindowEntry(id: id, pid: pid, app: "", title: nil, bounds: CGRect(x: left, y: top, width: across, height: down))
        }
        return try Screen(display: display, bounds: CGRect(x: x, y: y, width: width, height: height), application: pid, target: target)
    }

    func point(_ x: Int?, _ y: Int?) throws -> CGPoint {
        guard let x, let y, (0..<width).contains(x), (0..<height).contains(y) else {
            throw Failure("Use coordinates within the \(width) × \(height) screenshot, starting at (0, 0).")
        }
        return CGPoint(
            x: bounds.minX + CGFloat(x) * bounds.width / CGFloat(width),
            y: bounds.minY + CGFloat(y) * bounds.height / CGFloat(height)
        )
    }
}

struct Request: Decodable {
    enum Action: String, Decodable {
        case status, context, screenshot, click, move, drag, scroll, type, key, press, wait, batch
        case readScreen = "read_screen"
        case doubleClick = "double_click"
        case rightClick = "right_click"
        case openApp = "open_app"
    }

    static let batchLimit = 20
    static let batchWaitLimit: TimeInterval = 5

    let action: Action
    let frame: String?
    let display: CGDirectDisplayID?
    let x, y, endX, endY, lines, ms: Int?
    let text, key, query, app: String?
    let window: Bool?
    let windowId: CGWindowID?
    let element: ControlRef?
    let actions: [Request]?

    /// What the caller saw when it chose this input.
    func observedScreen() throws -> Screen {
        let screen = try Screen.observed(frame)
        guard windowId == nil || windowId == screen.target?.id else {
            throw Failure("The frame belongs to another window. Use the frame from the latest result.")
        }
        try checkFrame(on: screen)
        return screen
    }

    func checkFrame(on screen: Screen) throws {
        guard frame == screen.frame, display == nil || display == screen.display else {
            throw Failure("Capture the screen again and use its frame. The display or target window may have changed.")
        }
    }

    func input(on screen: Screen) throws -> Input {
        try checkFrame(on: screen)
        return try gesture(on: screen)
    }

    /// Validates a single input or a whole batch before any event is posted.
    func steps(on screen: Screen) throws -> [Step] {
        try checkFrame(on: screen)
        guard action == .batch else { return [try step(on: screen, waited: 0).step] }
        guard let actions, (1...Self.batchLimit).contains(actions.count) else {
            throw Failure("Send 1–\(Self.batchLimit) actions in a batch.")
        }
        var waited: TimeInterval = 0
        return try actions.enumerated().map { index, request in
            do {
                let result = try request.step(on: screen, waited: waited)
                waited = result.waited
                return result.step
            } catch let failure as Failure {
                throw Failure("Step \(index + 1): \(failure.error) Nothing was sent.")
            }
        }
    }

    private func step(on screen: Screen, waited: TimeInterval) throws -> (step: Step, waited: TimeInterval) {
        switch action {
        case .press:
            guard let element else { throw Failure("Press needs an element id from the latest result.") }
            try element.validate()
            if let target = screen.target, !element.belongs(to: target) {
                throw Failure("The control belongs to another window. Inspect the target again.")
            }
            return (.press(element), waited)
        case .type where element != nil:
            guard let element, case .type(let text) = try gesture(on: screen) else { throw Failure("Expected text to type.") }
            try element.validate()
            if let target = screen.target, !element.belongs(to: target) {
                throw Failure("The control belongs to another window. Inspect the target again.")
            }
            return (.enter(text, element), waited)
        case .wait:
            guard let ms, (50...3000).contains(ms) else { throw Failure("Wait between 50 and 3000 ms.") }
            let total = waited + TimeInterval(ms) / 1000
            guard total <= Self.batchWaitLimit else {
                throw Failure("A batch can wait at most \(Int(Self.batchWaitLimit)) seconds in total.")
            }
            return (.wait(TimeInterval(ms) / 1000), total)
        case .status, .context, .screenshot, .readScreen, .openApp, .batch:
            throw Failure("Batches accept only click, double_click, right_click, move, drag, scroll, type, key, press and wait.")
        default:
            return (.input(try gesture(on: screen)), waited)
        }
    }

    private func gesture(on screen: Screen) throws -> Input {
        func pointer(_ x: Int?, _ y: Int?) throws -> CGPoint {
            let point = try screen.point(x, y)
            guard screen.target?.bounds.contains(point) != false else {
                throw Failure("Use coordinates inside the selected window.")
            }
            return point
        }
        switch action {
        case .click, .doubleClick, .rightClick:
            return .click(try pointer(x, y), right: action == .rightClick, count: action == .doubleClick ? 2 : 1)
        case .move:
            return .move(try screen.point(x, y))
        case .drag:
            return .drag(try pointer(x, y), try pointer(endX, endY))
        case .scroll:
            guard let lines, (-50...50).contains(lines), lines != 0 else {
                throw Failure("Scroll by 1–50 lines, positive for down or negative for up.")
            }
            return .scroll(try pointer(x, y), Int32(lines))
        case .type:
            guard let text, !text.isEmpty, text.utf16.count <= 2000, !text.contains("\0") else {
                throw Failure("Supply 1–2000 UTF-16 units of text without null characters.")
            }
            return .type(text)
        case .key:
            return try .key(Shortcut(key ?? ""))
        default:
            throw Failure("Expected an input action.")
        }
    }
}

/// One validated unit of work in an input call.
enum Step: Equatable {
    case input(Input)
    case press(ControlRef)
    case enter(String, ControlRef)
    case wait(TimeInterval)

    @MainActor func perform(on screen: Screen) throws {
        switch self {
        case .input(let input):
            try input.post(on: screen)
        case .press(let element):
            try Accessibility.press(element, on: screen)
        case .enter(let text, let element):
            try Accessibility.enter(text, into: element, on: screen)
        case .wait(let seconds):
            ComputerUse.pump(for: seconds)
        }
    }
}

struct Shortcut: Equatable {
    let code: CGKeyCode
    let flags: CGEventFlags

    private static let modifiers: [String: CGEventFlags] = [
        "cmd": .maskCommand, "ctrl": .maskControl, "shift": .maskShift, "alt": .maskAlternate,
    ]
    // Physical positions on the US keyboard. Arbitrary text goes through Unicode events.
    private static let keys: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19,
        "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28,
        "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "enter": 36,
        "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45,
        "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50, "backspace": 51, "escape": 53,
        "home": 115, "pageup": 116, "delete": 117, "end": 119, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126,
    ]

    init(_ shortcut: String) throws {
        var parts = shortcut.lowercased().components(separatedBy: "+")
        guard let key = parts.popLast(), let code = Self.keys[key] else {
            throw Failure("Unknown key. Use a single key or shortcut such as cmd+shift+s.")
        }
        var flags: CGEventFlags = []
        for modifier in parts {
            guard let flag = Self.modifiers[modifier], !flags.contains(flag) else {
                throw Failure("Use each modifier at most once (cmd, ctrl, alt, shift).")
            }
            flags.insert(flag)
        }
        self.flags = flags
        self.code = code
    }
}
