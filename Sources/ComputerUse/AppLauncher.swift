import AppKit

/// Selects a running app without sending a reopen event, or requests a background launch.
enum AppLauncher {
    static let folders = [
        "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
        NSHomeDirectory() + "/Applications",
    ]

    /// Accepts an app name ("Calculator") or a bundle identifier ("com.apple.calculator"), never a path.
    static func validate(_ name: String?) throws -> String {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard (1...100).contains(name.count), !name.contains("/"), !name.contains(":"), !name.hasPrefix("."),
              !name.contains("\0") else {
            throw Failure("Name an app, such as Calculator, or give its bundle identifier.")
        }
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    static func isBundleIdentifier(_ name: String) -> Bool {
        name.wholeMatch(of: /[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+/) != nil
    }

    static func same(_ name: String?, _ other: String) -> Bool {
        name?.compare(other, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    @MainActor static func locate(_ name: String) throws -> URL {
        let running = NSWorkspace.shared.runningApplications.first {
            $0.activationPolicy == .regular && (same($0.localizedName, name) || $0.bundleIdentifier == name)
        }
        if let url = running?.bundleURL { return url }
        if isBundleIdentifier(name), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) {
            return url
        }
        let files = FileManager.default
        for folder in folders {
            guard let entries = try? files.contentsOfDirectory(atPath: folder) else { continue }
            if let match = entries.first(where: { $0.hasSuffix(".app") && same(String($0.dropLast(4)), name) }) {
                return URL(fileURLWithPath: folder).appendingPathComponent(match)
            }
        }
        throw Failure("No app named \(name) was found in the Applications folders.")
    }

    struct Opened: Encodable {
        let opened: String
        /// True when the user has the app in front. Input is blocked in that case.
        let active: Bool
        let state: ControlState

        enum Keys: String, CodingKey { case opened, active }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: Keys.self)
            try container.encode(opened, forKey: .opened)
            try container.encode(active, forKey: .active)
            try state.encode(to: encoder)
        }
    }

    @MainActor static func open(_ request: Request) async throws -> Opened {
        let name = try validate(request.app)
        let url = try locate(name)
        let app: NSRunningApplication
        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL == url }) {
            app = running
        } else {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        }

        let deadline = Date(timeIntervalSinceNow: 5)
        repeat {
            ComputerUse.pump(for: 0.1)
            if let window = WindowList.onScreen().first(where: { entry in
                entry.pid == app.processIdentifier && (request.display.map { entry.bounds.intersects(CGDisplayBounds($0)) } ?? true)
            }) {
                let screen = try Screen.current(request.display, windowId: window.id)
                guard screen.application == app.processIdentifier else { break }
                return Opened(opened: app.localizedName ?? name, active: app.isActive, state: ControlState(screen: screen))
            }
        } while Date() < deadline && !app.isTerminated
        throw Failure("No on-screen window for \(name) was found. Check context for available windows.")
    }
}
