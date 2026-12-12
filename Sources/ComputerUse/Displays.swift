import AppKit

struct Display: Encodable, Equatable {
    let id: CGDirectDisplayID
    let name: String
    let main: Bool
    let width, height: Int
    // Desktop origins use Quartz points. All action coordinates are local to the scaled display.
    let originX, originY: Int

    init(_ screen: Screen, name: String, main: Bool) {
        id = screen.display
        self.name = name
        self.main = main
        width = screen.width
        height = screen.height
        originX = Int(screen.bounds.minX)
        originY = Int(screen.bounds.minY)
    }
}

struct DesktopStatus: Encodable {
    let screenRecording: Bool
    let accessibility: Bool
    let input: Bool
    let displays: [Display]

    @MainActor init() throws {
        screenRecording = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
        input = CGPreflightPostEventAccess()
        displays = try NSScreen.screens.compactMap { device in
            guard let id = device.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  CGDisplayIsActive(id) != 0, CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay else { return nil }
            let screen = try Screen(display: id, bounds: CGDisplayBounds(id), application: 0)
            return Display(screen, name: device.localizedName, main: id == CGMainDisplayID())
        }
    }
}

extension Screen {
    @MainActor static func current(_ requested: CGDirectDisplayID? = nil) throws -> Screen {
        let display = requested ?? CGMainDisplayID()
        guard CGDisplayIsActive(display) != 0, CGDisplayMirrorsDisplay(display) == kCGNullDirectDisplay else {
            throw Failure("The requested display is unavailable. Check context for active displays.")
        }
        guard let app = NSWorkspace.shared.frontmostApplication else {
            throw Failure("No foreground application was found. Check that the Mac is unlocked.")
        }
        return try Screen(display: display, bounds: CGDisplayBounds(display), application: app.processIdentifier)
    }

    func checkKeyboardTarget(_ focusedWindow: CGRect?) throws {
        if let focusedWindow, !focusedWindow.intersects(bounds) {
            throw Failure("Keyboard focus is on another display. Focus the target and inspect its display before typing.")
        }
    }

    struct Position: Encodable, Hashable {
        let x, y: Int
    }

    /// Convert global accessibility and window coordinates to local screenshot pixels.
    func position(_ point: CGPoint) -> Position? {
        guard bounds.contains(point) else { return nil }
        return Position(
            x: min(width - 1, Int((point.x - bounds.minX) * CGFloat(width) / bounds.width)),
            y: min(height - 1, Int((point.y - bounds.minY) * CGFloat(height) / bounds.height))
        )
    }

    func center(of rect: CGRect) -> Position? {
        let intersection = rect.intersection(bounds)
        guard !intersection.isEmpty else { return nil }
        return position(CGPoint(x: intersection.midX, y: intersection.midY))
    }
}
