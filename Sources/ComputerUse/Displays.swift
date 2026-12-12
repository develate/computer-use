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
    @MainActor static func current(_ requested: CGDirectDisplayID? = nil, windowId: CGWindowID? = nil,
                                   selectTop: Bool = false) throws -> Screen {
        let entries = WindowList.onScreen()
        let selected = windowId.flatMap { id in entries.first { $0.id == id } }
        let display: CGDirectDisplayID
        if let requested {
            display = requested
        } else if let selected {
            let center = CGPoint(x: selected.bounds.midX, y: selected.bounds.midY)
            let displays = try DesktopStatus().displays
            display = displays.first { CGDisplayBounds($0.id).contains(center) }?.id
                ?? displays.first { CGDisplayBounds($0.id).intersects(selected.bounds) }?.id
                ?? CGMainDisplayID()
        } else {
            display = CGMainDisplayID()
        }
        guard CGDisplayIsActive(display) != 0, CGDisplayMirrorsDisplay(display) == kCGNullDirectDisplay else {
            throw Failure("The requested display is unavailable. Check context for active displays.")
        }
        let bounds = CGDisplayBounds(display)
        let target: WindowEntry?
        if windowId != nil {
            guard let selected, selected.bounds.intersects(bounds) else {
                throw Failure("The selected window is unavailable on this display. Use context to select a window.")
            }
            target = selected
        } else {
            target = selectTop ? entries.first { $0.bounds.intersects(bounds) } : nil
        }
        return try Screen(display: display, bounds: bounds, application: 0, target: target)
    }

    @MainActor func refreshed() throws -> Screen {
        try Screen.current(display, windowId: target?.id)
    }

    func backgroundTarget(frontmost: pid_t?) throws -> WindowEntry {
        guard let target, target.pid > 0 else {
            throw Failure("Select a background window with open_app or context and windowId first.")
        }
        guard let frontmost, frontmost != target.pid else {
            throw Failure("The target app is in use. Leave it in the background before sending input.")
        }
        return target
    }

    @MainActor func checkedTarget() throws -> WindowEntry {
        ComputerUse.pump(for: 0)
        guard try refreshed().frame == frame else {
            throw Failure("The display or target window changed. Inspect it again.")
        }
        return try backgroundTarget(frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier)
    }

    func checkKeyboardTarget(_ focusedWindow: CGRect?) throws {
        guard let target, Accessibility.sameFrame(focusedWindow, target.bounds) else {
            throw Failure("Cannot confirm keyboard focus in the selected background window. Inspect the app again.")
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
