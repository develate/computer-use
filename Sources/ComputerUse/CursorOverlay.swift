import AppKit

/// The per-turn channel contains only the latest two global Quartz coordinates.
/// No window content, keyboard events or input commands cross this channel.
enum CursorChannel {
    static func open(_ path: String, writing: Bool) -> FileHandle? {
        let name = URL(fileURLWithPath: path).lastPathComponent
        guard name.wholeMatch(of: /computer-cursor-[a-f0-9]{32}/) != nil else { return nil }
        let descriptor = Darwin.open(path, (writing ? O_WRONLY : O_RDONLY) | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0, metadata.st_uid == geteuid(), metadata.st_nlink == 1,
              metadata.st_mode & S_IFMT == S_IFREG, metadata.st_mode & 0o777 == 0o600 else {
            Darwin.close(descriptor)
            return nil
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    static func openForWriting() throws -> FileHandle? {
        guard let path = ProcessInfo.processInfo.environment["DEVELATE_CURSOR_PATH"] else { return nil }
        guard let file = open(path, writing: true) else {
            throw Failure("Computer sharing ended or its cursor is unavailable.")
        }
        return file
    }

    static func position() -> CGPoint? {
        guard let path = ProcessInfo.processInfo.environment["DEVELATE_CURSOR_PATH"],
              let file = open(path, writing: false) else { return nil }
        defer { try? file.close() }
        return try? latest(in: file)
    }

    static func publish(_ point: CGPoint, to file: FileHandle?) throws {
        guard let file else { return }
        let bytes = try JSONEncoder().encode([Int(point.x.rounded()), Int(point.y.rounded())])
        // Fixed-size writes keep readers from seeing a suffix of the previous position.
        try file.seek(toOffset: 0)
        try file.write(contentsOf: bytes + Data(repeating: 32, count: 64 - bytes.count))
    }

    static func latest(in file: FileHandle) throws -> CGPoint? {
        try file.seek(toOffset: 0)
        guard let data = try file.read(upToCount: 64), data.count == 64,
              let pair = try? JSONDecoder().decode([Int32].self, from: data), pair.count == 2 else { return nil }
        return CGPoint(x: Int(pair[0]), y: Int(pair[1]))
    }

    static func panelOrigin(at point: CGPoint, mainHeight: CGFloat, size: CGSize) -> CGPoint {
        CGPoint(x: point.x - size.width / 2, y: mainHeight - point.y - size.height / 2)
    }
}

@MainActor
enum CursorOverlay {
    static let title = "develate Code • Computer pointer"

    static func run(path: String, expiresAt: TimeInterval) {
        let duration = expiresAt - Date().timeIntervalSince1970
        guard duration > 0, let channel = CursorChannel.open(path, writing: false) else { return }
        defer {
            var original = stat()
            var current = stat()
            if fstat(channel.fileDescriptor, &original) == 0, lstat(path, &current) == 0,
               original.st_dev == current.st_dev, original.st_ino == current.st_ino {
                try? FileManager.default.removeItem(atPath: path)
            }
            try? channel.close()
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let size = CGSize(width: 84, height: 84)
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = title
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .init(rawValue: Int(CGWindowLevelForKey(.cursorWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.contentView = CursorView(frame: CGRect(origin: .zero, size: size))

        let changes = DispatchSource.makeFileSystemObjectSource(fileDescriptor: channel.fileDescriptor,
                                                               eventMask: [.delete, .write, .rename], queue: .main)
        let parent = DispatchSource.makeProcessSource(identifier: getppid(), eventMask: .exit, queue: .main)
        let timeout = DispatchSource.makeTimerSource(queue: .main)
        timeout.schedule(deadline: .now() + min(1800, duration))
        let stop: @MainActor () -> Void = {
            panel.orderOut(nil)
            app.stop(nil)
            // Wake AppKit if the stop came from a dispatch source between events.
            if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                              timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                app.postEvent(event, atStart: true)
            }
        }
        let update: @MainActor () -> Void = {
            guard let point = try? CursorChannel.latest(in: channel) else { return }
            let height = CGDisplayBounds(CGMainDisplayID()).height
            panel.setFrameOrigin(CursorChannel.panelOrigin(at: point, mainHeight: height, size: size))
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
        changes.setEventHandler {
            if changes.data.contains(.delete) || changes.data.contains(.rename) { stop() }
            else { update() }
        }
        parent.setEventHandler { stop() }
        timeout.setEventHandler { stop() }
        changes.resume()
        parent.resume()
        timeout.resume()
        defer {
            changes.cancel()
            parent.cancel()
            timeout.cancel()
        }
        guard FileManager.default.fileExists(atPath: path), getppid() != 1 else { return }
        update()
        app.run()
    }
}

private final class CursorView: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        // The hollow ring leaves the target visible underneath the physical pointer.
        let accent = NSColor(srgbRed: 0.41, green: 0.20, blue: 0.99, alpha: 1)
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 25, dy: 25))
        NSColor.white.setStroke()
        ring.lineWidth = 5
        ring.stroke()
        accent.setStroke()
        ring.lineWidth = 3
        ring.stroke()

        let arrow = NSBezierPath()
        arrow.move(to: CGPoint(x: 49, y: 49))
        for point in [CGPoint(x: 57, y: 76), CGPoint(x: 62, y: 67), CGPoint(x: 70, y: 75),
                      CGPoint(x: 75, y: 70), CGPoint(x: 67, y: 62), CGPoint(x: 76, y: 57)] {
            arrow.line(to: point)
        }
        arrow.close()
        arrow.lineJoinStyle = .round
        arrow.lineWidth = 3
        NSColor.white.setStroke()
        arrow.stroke()
        accent.setFill()
        arrow.fill()
    }
}
