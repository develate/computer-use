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

    private func moved(id: CGWindowID = 7, pid: pid_t = 42, x: CGFloat = 0, y: CGFloat = 0, wider: CGFloat = 0,
                       onScreen: Bool = true) -> WindowEntry {
        WindowEntry(id: id, pid: pid, app: "Editor", title: "Saved",
                    bounds: CGRect(x: 100 + x, y: 50 + y, width: 400 + wider, height: 600), onScreen: onScreen)
    }

    @Test func anObservedFrameDescribesItsScreenAgain() throws {
        let view = try screen(window)
        let observed = try Screen.observed(view.frame)
        #expect(observed.frame == view.frame)
        #expect(observed.target?.id == 7 && observed.target?.pid == 42 && observed.target?.bounds == window.bounds)
        let left = try Screen(display: 8, bounds: CGRect(x: -2560, y: -200, width: 2560, height: 1440), application: 0,
                              target: moved(x: -900.5, y: -90))
        #expect(try Screen.observed(left.frame).frame == left.frame)
        #expect(try Screen.observed("1-0,0-2880x1800-42").target == nil)
        for frame in [nil, "", "latest", view.frame + "-1", "1-0,0-0x0-42"] {
            #expect(throws: Failure.self) { try Screen.observed(frame) }
        }
    }

    @Test func inputFollowsAWindowTheUserMovedCoveredOrHid() throws {
        let view = try screen(window)
        let point = CGPoint(x: 120, y: 130)
        #expect(try view.carry(point, to: view.located(moved())) == point)
        #expect(try view.carry(point, to: view.located(moved(x: 1500, y: -40))) == CGPoint(x: 1620, y: 90))
        #expect(try view.located(moved(onScreen: false)).onScreen == false)
    }

    @Test func aClosedReplacedOrResizedWindowStopsPointerInput() throws {
        let view = try screen(window)
        #expect(throws: Failure.self) { try view.located(nil) }
        #expect(throws: Failure.self) { try view.located(moved(id: 8)) }
        #expect(throws: Failure.self) { try view.located(moved(pid: 43)) }
        #expect(throws: Failure.self) { try view.located(moved(wider: 80)) }
        // Controls and keystrokes do not depend on coordinates.
        #expect(try view.located(moved(wider: 80), anySize: true).id == 7)
        #expect(throws: Failure.self) { try screen(nil).located(window) }
    }

    @Test func windowIdsDecideBeforeGeometry() {
        #expect(window.matches(id: 7, bounds: nil))
        #expect(!window.matches(id: 8, bounds: window.bounds))
        #expect(window.matches(id: nil, bounds: window.bounds))
        #expect(!window.matches(id: nil, bounds: window.bounds.offsetBy(dx: 10, dy: 0)))
        #expect(!window.matches(id: nil, bounds: nil))
    }

    @Test func theForegroundIsReturnedOnlyWhenTheTargetTookIt() {
        func taken(from previous: pid_t? = 9, to current: pid_t? = 42, sinceUserSwitch: TimeInterval = 5) -> Bool {
            Foreground.wasTaken(from: previous, to: current, by: 42, sinceUserSwitch: sinceUserSwitch, elapsed: 1)
        }
        #expect(taken())
        #expect(!taken(sinceUserSwitch: 0.4))
        #expect(!taken(from: 42))
        #expect(!taken(to: 9))
        #expect(!taken(to: 77))
        #expect(!taken(from: nil))
    }

    @Test func typingCanNameAControlOfTheSelectedWindow() throws {
        let view = try screen(window)
        func request(_ windowId: Int, _ extra: String = "") throws -> Request {
            let element = #"{"pid":42,"windowId":\#(windowId),"window":[100,50,400,600],"path":"1","role":"TextField"}"#
            return try JSONDecoder().decode(Request.self, from: Data(
                #"{"action":"type","text":"hi","frame":"\#(view.frame)","element":\#(element)\#(extra)}"#.utf8))
        }
        guard case .enter(let text, let element) = try #require(request(7).steps(on: view).first) else {
            Issue.record("Expected text for a control")
            return
        }
        #expect(text == "hi" && element.windowId == 7)
        #expect(throws: Failure.self) { try request(8).steps(on: view) }
        #expect(try request(7, #","windowId":7"#).observedScreen().target?.id == 7)
        #expect(throws: Failure.self) { try request(7, #","windowId":9"#).observedScreen() }
    }

    @Test func hiddenWindowsAreMarkedAndOfferNoCoordinates() throws {
        let view = try screen(window)
        let entry = try #require(DesktopContext.Window(windowId: 7, app: "Editor", title: "Draft", bounds: window.bounds,
                                                      on: view, selected: 1, hidden: true))
        #expect(entry.hidden == true && entry.x == nil && entry.y == nil)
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
