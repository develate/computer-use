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
    /// A window ID wins over the requested display, because the user may have moved the window since.
    @MainActor static func current(_ requested: CGDirectDisplayID? = nil, windowId: CGWindowID? = nil,
                                   selectTop: Bool = false) throws -> Screen {
        if let windowId {
            guard let target = WindowList.find(windowId) else {
                throw Failure("The selected window was closed. Use context to select a window.")
            }
            let display = home(of: target.bounds, preferring: requested)
            return try Screen(display: display, bounds: CGDisplayBounds(display), application: 0, target: target)
        }
        let display = requested ?? CGMainDisplayID()
        guard isUsable(display) else {
            throw Failure("The requested display is unavailable. Check context for active displays.")
        }
        let bounds = CGDisplayBounds(display)
        let target = selectTop ? WindowList.onScreen().first { $0.bounds.intersects(bounds) } : nil
        return try Screen(display: display, bounds: bounds, application: 0, target: target)
    }

    private static func isUsable(_ display: CGDirectDisplayID) -> Bool {
        CGDisplayIsActive(display) != 0 && CGDisplayMirrorsDisplay(display) == kCGNullDirectDisplay
    }

    /// The requested display while it still shows part of the window, otherwise the one that does.
    private static func home(of window: CGRect, preferring requested: CGDirectDisplayID?) -> CGDirectDisplayID {
        if let requested, isUsable(requested), CGDisplayBounds(requested).intersects(window) { return requested }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(UInt32(ids.count), &ids, &count)
        let displays = ids.prefix(Int(count)).filter(isUsable)
        let center = CGPoint(x: window.midX, y: window.midY)
        return displays.first { CGDisplayBounds($0).contains(center) }
            ?? displays.first { CGDisplayBounds($0).intersects(window) } ?? CGMainDisplayID()
    }

    @MainActor func refreshed() throws -> Screen {
        try Screen.current(display, windowId: target?.id)
    }

    /// Inspect a window that may be moving. Dragging it delays the result instead of failing the call.
    @MainActor static func observing<Result>(_ screen: () throws -> Screen, _ inspect: (Screen) throws -> Result) throws -> Result {
        let deadline = Date(timeIntervalSinceNow: 3)
        while true {
            let before = try screen()
            let result = try inspect(before)
            if try before.refreshed().frame == before.frame { return result }
            guard Date() < deadline else {
                throw Failure("The window kept moving or resizing. Inspect it again in a moment.")
            }
            ComputerUse.pump(for: 0.1)
        }
    }

    /// Where the observed window is now. It may have moved, or been covered or hidden. Pointer input
    /// also needs the observed size, because resizing moves the contents under the coordinates.
    func located(_ found: WindowEntry?, anySize: Bool = false) throws -> WindowEntry {
        guard let target, target.pid > 0 else {
            throw Failure("Select a window with open_app or context and windowId first.")
        }
        guard let found, found.id == target.id, found.pid == target.pid else {
            throw Failure("The selected window was closed. Use context to select a window.")
        }
        guard anySize || found.sameSize(as: target) else {
            throw Failure("The selected window was resized. Inspect it again for new coordinates.")
        }
        return found
    }

    func liveTarget(anySize: Bool = false) throws -> WindowEntry {
        try located(target.flatMap { WindowList.find($0.id) }, anySize: anySize)
    }

    /// An observed point, carried along with the window.
    func carry(_ point: CGPoint, to live: WindowEntry) -> CGPoint {
        guard let target else { return point }
        return CGPoint(x: point.x + live.bounds.minX - target.bounds.minX, y: point.y + live.bounds.minY - target.bounds.minY)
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
