import CoreGraphics
import Foundation
import Testing
@testable import ComputerUse

struct DisplayTests {
    private let left: Screen

    init() throws {
        left = try Screen(display: 8, bounds: CGRect(x: -2560, y: -200, width: 2560, height: 1440), application: 42)
    }

    @Test func externalDisplayAndWindowCentersUseLocalPixels() throws {
        let display = Display(left, name: "Studio", main: false)
        #expect(display.id == 8)
        #expect(!display.main)
        #expect(display.width == 1440)
        #expect(display.height == 810)
        #expect(display.originX == -2560)
        #expect(display.originY == -200)
        let global = try left.point(720, 405)
        #expect(global == CGPoint(x: -1280, y: 520))
        #expect(left.position(global) == Screen.Position(x: 720, y: 405))
        #expect(left.position(.zero) == nil)

        let window = try #require(DesktopContext.Window(windowId: 7, app: "Editor", title: "  File\n title ",
                                                       bounds: left.bounds, on: left, selected: 8))
        #expect(window.display == 8)
        #expect(window.title == "File title")
        #expect(window.x == 720)
        #expect(window.y == 405)
        let remote = try #require(DesktopContext.Window(windowId: 7, app: "Editor", title: "Another screen",
                                                       bounds: left.bounds, on: left, selected: 1))
        #expect(remote.title == "Another screen")
        #expect(remote.display == 8)
        #expect(remote.x == nil && remote.y == nil)
        let split = CGRect(x: -320, y: 360, width: 800, height: 320)
        #expect(left.center(of: split) == Screen.Position(x: 1350, y: 405))
        let other = CGRect(x: 0, y: 0, width: 512, height: 512)
        #expect(DesktopContext.Window(windowId: 7, app: "Other", title: nil, bounds: other, on: left, selected: 8) == nil)
        #expect(throws: Failure.self) { try left.checkKeyboardTarget(other) }
        #expect(throws: Failure.self) { try left.checkKeyboardTarget(left.bounds) }
    }

    @Test func rearrangementOrWrongDisplayInvalidatesInput() throws {
        let frame = left.frame
        let request = try JSONDecoder().decode(Request.self, from: Data(
            #"{"action":"move","frame":"\#(frame)","display":8,"x":720,"y":405}"#.utf8
        ))
        #expect(try request.input(on: left) == .move(CGPoint(x: -1280, y: 520)))
        let relocated = try Screen(display: 8, bounds: left.bounds.offsetBy(dx: 5120, dy: 0), application: 42)
        #expect(throws: Failure.self) { try request.input(on: relocated) }
        let wrong = try JSONDecoder().decode(Request.self, from: Data(
            #"{"action":"move","frame":"\#(frame)","display":1,"x":720,"y":405}"#.utf8
        ))
        #expect(throws: Failure.self) { try wrong.input(on: left) }
    }

    @Test func textFilteringMatchesRolesWindowTitlesAndLabelsWithoutCaseOrDiacritics() {
        #expect(DesktopContext.matches("cafe", "Editor", "Café notes"))
        #expect(DesktopContext.matches("button", nil, "AXButton"))
        #expect(!DesktopContext.matches("Save", nil, "Open"))
        #expect(DesktopContext.matches(nil, nil))
    }

    @Test func contextOmitsSecureFieldsAndBoundsLabelLength() throws {
        func control(role: String, subrole: String?) -> DesktopContext.Control? {
            DesktopContext.Control(role: role, subrole: subrole, label: String(repeating: "a", count: 300),
                                   bounds: left.bounds, on: left, focused: true, disabled: false, selected: true)
        }
        #expect(control(role: "AXTextField", subrole: "AXSecureTextField") == nil)
        #expect(control(role: "AXSecureTextField", subrole: nil) == nil)
        let tab = try #require(control(role: "AXTab", subrole: nil))
        #expect(tab.role == "Tab")
        #expect(tab.label?.count == 96)
        #expect(tab.focused == true)
        #expect(tab.disabled == nil)
        #expect(tab.selected == true)
        #expect(tab.x == 720)
        #expect(tab.y == 405)
    }

    @Test func cursorUsesGlobalQuartzCoordinatesAndTracksDragEnd() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("computer-cursor-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: ""))
        try #require(FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]))
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = try #require(CursorChannel.open(url.path, writing: false))
        let writer = try #require(CursorChannel.open(url.path, writing: true))
        defer {
            try? reader.close()
            try? writer.close()
        }
        #expect(try CursorChannel.latest(in: reader) == nil)
        let events = try Input.drag(CGPoint(x: -2000, y: -180), CGPoint(x: -4, y: 16)).events()
        for (event, _) in events where event.type == .mouseMoved || event.type == .leftMouseDragged {
            try CursorChannel.publish(event.location, to: writer)
            let current = try #require(try CursorChannel.latest(in: reader))
            #expect(current.x == event.location.x.rounded())
            #expect(current.y == event.location.y.rounded())
        }
        #expect(try CursorChannel.latest(in: reader) == CGPoint(x: -4, y: 16))
        let origin = CursorChannel.panelOrigin(at: CGPoint(x: -2000, y: -180), mainHeight: 900,
                                              size: CGSize(width: 84, height: 84))
        #expect(origin == CGPoint(x: -2042, y: 1038))
        try FileManager.default.removeItem(at: url)
        #expect(CursorChannel.open(url.path, writing: true) == nil)
    }
}
