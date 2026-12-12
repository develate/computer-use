import CoreGraphics
import Foundation
import Testing
@testable import ComputerUse

struct BackgroundTests {
    private let window = WindowEntry(id: 7, pid: 42, app: "Editor", title: "Draft",
                                     bounds: CGRect(x: 100, y: 50, width: 400, height: 600))

    private func screen(_ target: WindowEntry?) throws -> Screen {
        try Screen(display: 1, bounds: CGRect(x: 0, y: 0, width: 1200, height: 900), application: 0, target: target)
    }

    @Test func switchingForegroundAppsDoesNotRetargetInput() throws {
        let view = try screen(window)
        #expect(try view.backgroundTarget(frontmost: 100) == window)
        #expect(try view.backgroundTarget(frontmost: 200) == window)
        #expect(throws: Failure.self) { try view.backgroundTarget(frontmost: window.pid) }
        #expect(throws: Failure.self) { try view.backgroundTarget(frontmost: nil) }
        #expect(throws: Failure.self) { try screen(nil).backgroundTarget(frontmost: 100) }
        try view.checkKeyboardTarget(window.bounds)
        #expect(throws: Failure.self) { try view.checkKeyboardTarget(nil) }
        #expect(throws: Failure.self) { try view.checkKeyboardTarget(window.bounds.offsetBy(dx: 10, dy: 0)) }
    }

    @Test func framesBindWindowIdentityAndGeometryButAllowTitleChanges() throws {
        let frame = try screen(window).frame
        func changed(id: CGWindowID = 7, pid: pid_t = 42, delta: CGFloat = 0) throws -> String {
            try screen(WindowEntry(id: id, pid: pid, app: "Editor", title: "Saved",
                                   bounds: window.bounds.offsetBy(dx: delta, dy: 0))).frame
        }
        #expect(try changed() == frame)
        #expect(try changed(id: 8) != frame)
        #expect(try changed(pid: 43) != frame)
        #expect(try changed(delta: 4) != frame)
    }

    @Test(arguments: [
        #"{"action":"click","x":10,"y":100}"#,
        #"{"action":"drag","x":120,"y":100,"endX":501,"endY":230}"#,
        #"{"action":"press","element":{"pid":42,"windowId":8,"window":[100,50,400,600],"path":"1","role":"Button"}}"#,
        #"{"action":"press","element":{"pid":43,"window":[100,50,400,600],"path":"1","role":"Button"}}"#,
        #"{"action":"press","element":{"pid":42,"window":[200,50,400,600],"path":"1","role":"Button"}}"#,
    ])
    func batchRejectsAnUnrelatedWindowBeforePosting(_ step: String) throws {
        let view = try screen(window)
        let json = #"{"action":"batch","frame":"\#(view.frame)","actions":[{"action":"key","key":"a"},\#(step)]}"#
        let request = try JSONDecoder().decode(Request.self, from: Data(json.utf8))
        #expect(throws: Failure.self) { try request.steps(on: view) }
    }

    @Test func pointerGesturesAndUnicodeEventsAddressOnlyTheSelectedProcess() throws {
        let start = CGPoint(x: 120, y: 130)
        let gestures: [Input] = [.click(start, right: true, count: 1), .scroll(start, 3),
                                 .drag(start, CGPoint(x: 300, y: 240)), .type("test"), .key(try Shortcut("cmd+l"))]
        for gesture in gestures {
            for (event, _) in try gesture.events(for: window) {
                #expect(event.getIntegerValueField(.eventTargetUnixProcessID) == 42)
                if event.type != .keyDown && event.type != .keyUp {
                    let windowNumber = try #require(CGEventField(rawValue: 51))
                    #expect(event.getIntegerValueField(windowNumber) == 7)
                    if event.type == .scrollWheel { continue }
                    #expect(event.getIntegerValueField(.mouseEventWindowUnderMousePointer) == 7)
                    #expect(event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent) == 7)
                }
            }
        }
    }
}
