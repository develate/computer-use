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
    let width: Int
    let height: Int

    init(display: CGDirectDisplayID, bounds: CGRect, application: Int32) throws {
        guard bounds.width > 0, bounds.height > 0 else {
            throw Failure("No active display was found.")
        }
        self.display = display
        self.bounds = bounds
        self.application = application
        let scale = min(1, 1440 / max(bounds.width, bounds.height))
        width = max(1, Int((bounds.width * scale).rounded()))
        height = max(1, Int((bounds.height * scale).rounded()))
    }

    // Reject coordinates from another display size or a different foreground app.
    var frame: String {
        "\(display)-\(Int(bounds.minX)),\(Int(bounds.minY))-\(Int(bounds.width))x\(Int(bounds.height))-\(application)"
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
        case status, context, screenshot, click, move, drag, scroll, type, key
        case readScreen = "read_screen"
        case doubleClick = "double_click"
        case rightClick = "right_click"
    }

    let action: Action
    let frame: String?
    let display: CGDirectDisplayID?
    let x, y, endX, endY, lines: Int?
    let text, key, query: String?

    func input(on screen: Screen) throws -> Input {
        guard frame == screen.frame, display == nil || display == screen.display else {
            throw Failure("Capture the screen again and use its frame. The display or foreground app may have changed.")
        }
        switch action {
        case .click, .doubleClick, .rightClick:
            return .click(try screen.point(x, y), right: action == .rightClick, count: action == .doubleClick ? 2 : 1)
        case .move:
            return .move(try screen.point(x, y))
        case .drag:
            return .drag(try screen.point(x, y), try screen.point(endX, endY))
        case .scroll:
            guard let lines, (-50...50).contains(lines), lines != 0 else {
                throw Failure("Scroll by 1–50 lines, positive for down or negative for up.")
            }
            return .scroll(try screen.point(x, y), Int32(lines))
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
