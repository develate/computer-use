import AppKit

/// What an input call reports: how far it got and, flattened alongside, the state it left behind.
struct InputResult: Encodable {
    let ok: Bool
    let completed: Int
    let failed: String?
    let state: ControlState?
    let stateError: String?

    enum Keys: String, CodingKey { case ok, completed, failed, stateError }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(ok, forKey: .ok)
        try container.encode(completed, forKey: .completed)
        try container.encodeIfPresent(failed, forKey: .failed)
        try container.encodeIfPresent(stateError, forKey: .stateError)
        try state?.encode(to: encoder)
    }
}

/// MCP requests use a single JSON exchange. The separate cursor process only draws positions.
@main
struct ComputerUse {
    /// Long enough for most apps to redraw after a click, short next to a model round trip.
    static let settle: TimeInterval = 0.3

    /// Pump the main run loop so workspace notifications, such as a new foreground app, arrive.
    static func pump(for seconds: TimeInterval) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    @MainActor static func main() async {
        if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--cursor",
           let deadline = TimeInterval(CommandLine.arguments[3]) {
            CursorOverlay.run(path: CommandLine.arguments[2], expiresAt: deadline)
            return
        }

        let encoder = JSONEncoder()
        let output: Data
        do {
            let input = FileHandle.standardInput.readDataToEndOfFile()
            guard input.count <= 32768, let request = try? JSONDecoder().decode(Request.self, from: input) else {
                throw Failure("Invalid computer-use request.")
            }
            switch request.action {
            case .status:
                output = try encoder.encode(DesktopStatus())
            case .context:
                let screen = try Screen.current(request.display, windowId: request.windowId, selectTop: true)
                let context = try DesktopContext(screen: screen, query: request.query)
                guard try screen.frame == screen.refreshed().frame else {
                    throw Failure("The target window or display changed. Inspect the display again.")
                }
                output = try encoder.encode(context)
            case .screenshot, .readScreen:
                let screen = try Screen.current(request.display, windowId: request.windowId, selectTop: request.window == true)
                let snapshot = try await screen.capture(readText: request.action == .readScreen, query: request.query,
                                                        window: request.window == true || request.windowId != nil)
                output = try encoder.encode(snapshot)
            case .openApp:
                output = try encoder.encode(try await AppLauncher.open(request))
            default:
                output = try encoder.encode(try perform(request))
            }
        } catch {
            let failure = error as? Failure ?? Failure("Computer use failed. Check display availability and macOS privacy permissions.")
            output = (try? encoder.encode(failure)) ?? Data()
        }
        FileHandle.standardOutput.write(output)
    }

    /// Run every step against one frame, stop at the first failure, then report the new state.
    @MainActor static func perform(_ request: Request) throws -> InputResult {
        let screen = try Screen.current(request.display, windowId: request.windowId)
        let steps = try request.steps(on: screen)
        var completed = 0
        var failed: String?
        for (index, step) in steps.enumerated() {
            do {
                if index > 0 {
                    pump(for: 0)
                    guard try screen.refreshed().frame == screen.frame else {
                        throw Failure("The target window or display changed. Continue from the state below.")
                    }
                }
                try step.perform(on: screen)
                completed += 1
            } catch {
                // A single action keeps reporting failures as errors, as before batches existed.
                if steps.count == 1 { throw error }
                failed = "Step \(index + 1): " + ((error as? Failure)?.error ?? "The action failed.")
                break
            }
        }

        pump(for: settle)
        do {
            let after = try screen.refreshed()
            return InputResult(ok: failed == nil, completed: completed, failed: failed,
                               state: ControlState(screen: after), stateError: nil)
        } catch {
            return InputResult(ok: failed == nil, completed: completed, failed: failed, state: nil,
                               stateError: "Inspect the display again: " + ((error as? Failure)?.error ?? "it is unavailable."))
        }
    }
}
