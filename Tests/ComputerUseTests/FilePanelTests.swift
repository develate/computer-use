import CoreGraphics
import Testing
@testable import ComputerUse

struct FilePanelTests {
    @Test(arguments: [("/", true), ("/Users/me/a b.txt", true), ("~", true), ("~/Desktop", true),
                      ("report.txt", false), ("~draft", false), ("a/b", false), ("", false)])
    func onlyAbsoluteAndHomePathsOpenGoToFolder(_ text: String, _ expected: Bool) {
        #expect(FilePanel.isPath(text) == expected)
    }

    @Test(arguments: [
        ("cmd+shift+g", FilePanel.KeyAction.goTo, FilePanel.KeyAction.goTo), ("cmd+a", .selectAll, .selectAll),
        ("enter", .confirm, .post), ("escape", .cancel, .post), ("tab", .post, .post), ("shift+tab", .post, .post),
        ("down", .post, .post), ("cmd+d", .unsupported, .unsupported), ("ctrl+a", .unsupported, .unsupported),
    ])
    func shortcutsThatNeedAnActiveAppAreReplacedOrRefused(_ key: String, _ dialog: FilePanel.KeyAction,
                                                         _ goTo: FilePanel.KeyAction) throws {
        let shortcut = try Shortcut(key)
        #expect(FilePanel.action(for: shortcut, goToOpen: false) == dialog)
        #expect(FilePanel.action(for: shortcut, goToOpen: true) == goTo)
    }

    @Test func gesturesMoveWithTheirWindow() throws {
        let start = CGPoint(x: 10, y: 20), end = CGPoint(x: 30, y: 40)
        let shift = { (point: CGPoint) in CGPoint(x: point.x + 5, y: point.y - 5) }
        #expect(Input.drag(start, end).mapped(shift) == .drag(shift(start), shift(end)))
        #expect(Input.click(start, right: true, count: 2).mapped(shift) == .click(shift(start), right: true, count: 2))
        #expect(Input.scroll(start, 3).mapped(shift).points == [shift(start)])
        #expect(Input.type("hi").mapped(shift) == .type("hi") && Input.type("hi").points.isEmpty)
    }
}
