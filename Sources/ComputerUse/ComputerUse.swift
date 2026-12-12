import AppKit

/// MCP requests use a single JSON exchange. The separate cursor process only draws positions.
@main
struct ComputerUse {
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
                let screen = try Screen.current(request.display)
                let context = try DesktopContext(screen: screen, query: request.query)
                guard try screen == Screen.current(screen.display) else {
                    throw Failure("The foreground app or display changed. Inspect the display again.")
                }
                output = try encoder.encode(context)
            case .screenshot, .readScreen:
                let screen = try Screen.current(request.display)
                let snapshot = try await screen.capture(readText: request.action == .readScreen, query: request.query)
                output = try encoder.encode(snapshot)
            default:
                let screen = try Screen.current(request.display)
                try request.input(on: screen).post(on: screen)
                output = try encoder.encode(["ok": true])
            }
        } catch {
            let failure = error as? Failure ?? Failure("Computer use failed. Check display availability and macOS privacy permissions.")
            output = (try? encoder.encode(failure)) ?? Data()
        }
        FileHandle.standardOutput.write(output)
    }
}
