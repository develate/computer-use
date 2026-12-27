import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
@testable import ComputerUse

struct BatchTests {
    private let screen: Screen
    private let button = #"{"pid":42,"window":[100,50,400,600],"path":"0.3.1","role":"Button","label":"7"}"#

    init() throws {
        screen = try Screen(display: 1, bounds: CGRect(x: 0, y: 0, width: 2880, height: 1800), application: 42)
    }

    private func request(_ fields: String) throws -> Request {
        try JSONDecoder().decode(Request.self, from: Data(#"{"frame":"1-0,0-2880x1800-42",\#(fields)}"#.utf8))
    }

    @Test func batchKeepsOrderAndTranslatesEveryStepBeforeAnythingIsSent() throws {
        let batch = try request(#""action":"batch","actions":[{"action":"press","element":\#(button)},"#
            + #"{"action":"click","x":10,"y":20},{"action":"wait","ms":250},{"action":"key","key":"enter"}]"#)
        let steps = try batch.steps(on: screen)
        #expect(steps.count == 4)
        guard case .press(let element) = steps[0] else {
            Issue.record("Expected a press first")
            return
        }
        #expect(element.path == "0.3.1")
        #expect(element.bounds == CGRect(x: 100, y: 50, width: 400, height: 600))
        #expect(steps[1] == .input(.click(CGPoint(x: 20, y: 40), right: false, count: 1)))
        #expect(steps[2] == .wait(0.25))
        #expect(steps[3] == .input(.key(try Shortcut("enter"))))
    }

    @Test(arguments: [
        #""action":"batch","actions":[]"#,
        #""action":"batch","actions":[{"action":"click","x":1,"y":1},{"action":"click","x":-1,"y":1}]"#,
        #""action":"batch","actions":[{"action":"batch","actions":[{"action":"key","key":"a"}]}]"#,
        #""action":"batch","actions":[{"action":"screenshot"}]"#,
        #""action":"batch","actions":[{"action":"open_app","app":"Calculator"}]"#,
        #""action":"batch","actions":[{"action":"press"}]"#,
        #""action":"batch","actions":[{"action":"wait","ms":20}]"#,
        #""action":"batch","actions":[{"action":"wait","ms":3000},{"action":"wait","ms":2500}]"#,
        #""action":"batch","actions":[{"action":"press","element":{"pid":42,"window":[0,0,1,1],"path":"a.1","role":"Button"}}]"#,
        #""action":"batch","actions":[{"action":"press","element":{"pid":42,"window":[0,0,1],"path":"1","role":"Button"}}]"#,
    ])
    func invalidBatchesAreRejectedWhole(_ fields: String) throws {
        #expect(throws: Failure.self) { try request(fields).steps(on: screen) }
    }

    @Test func oversizedBatchAndStaleFrameAreRejected() throws {
        let steps = Array(repeating: #"{"action":"key","key":"a"}"#, count: Request.batchLimit + 1).joined(separator: ",")
        #expect(throws: Failure.self) { try request(#""action":"batch","actions":[\#(steps)]"#).steps(on: screen) }
        let moved = try Screen(display: 1, bounds: CGRect(x: 0, y: 0, width: 2880, height: 1800), application: 43)
        #expect(throws: Failure.self) { try request(#""action":"batch","actions":[{"action":"key","key":"a"}]"#).steps(on: moved) }
    }

    @Test func failingStepNamesItsPositionAndThatNothingWasSent() throws {
        let batch = try request(#""action":"batch","actions":[{"action":"key","key":"a"},{"action":"key","key":"nope"}]"#)
        #expect(throws: Failure("Step 2: Unknown key. Use a single key or shortcut such as cmd+shift+s. Nothing was sent.")) {
            try batch.steps(on: screen)
        }
    }

    @Test func singleInputsAndPressBecomeOneStep() throws {
        #expect(try request(#""action":"click","x":5,"y":5"#).steps(on: screen).count == 1)
        let press = try request(#""action":"press","element":\#(button)"#).steps(on: screen)
        #expect(press.count == 1)
    }

    @Test func controlPathsRoundTripAndRolesDropThePrefix() throws {
        #expect(ControlRef.path([0, 3, 12]) == "0.3.12")
        #expect(ControlRef.path([]) == nil)
        let element = ControlRef(pid: 1, window: [0, 0, 10, 10], path: "0.3.12", role: "Button", label: nil)
        #expect(try element.indices() == [0, 3, 12])
        #expect(DesktopContext.Control.displayRole("AXButton") == "Button")
        let control = try #require(DesktopContext.Control(role: "AXButton", subrole: nil, label: "7",
                                                          bounds: CGRect(x: 0, y: 0, width: 40, height: 40), on: screen,
                                                          focused: false, disabled: false, selected: false, path: "0.1"))
        let json = try #require(String(data: try JSONEncoder().encode(control), encoding: .utf8))
        #expect(json.contains(#""path":"0.1""#))
    }

    @Test func inputResultFlattensTheStateBesideTheOutcome() throws {
        let result = InputResult(ok: false, completed: 2, failed: "Step 3: gone", state: nil, stateError: "Inspect again")
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
        #expect(object["ok"] as? Bool == false)
        #expect(object["completed"] as? Int == 2)
        #expect(object["failed"] as? String == "Step 3: gone")
        #expect(object["stateError"] as? String == "Inspect again")
    }

    @Test func windowRegionsUseScaledPixelsAndClipToTheDisplay() throws {
        let window = CGRect(x: 200, y: 100, width: 800, height: 600)
        #expect(screen.region(of: window) == Snapshot.Region(x: 100, y: 50, width: 400, height: 300))
        let overhanging = CGRect(x: 2600, y: 1600, width: 800, height: 800)
        #expect(screen.region(of: overhanging) == Snapshot.Region(x: 1300, y: 800, width: 140, height: 100))
        #expect(screen.region(of: CGRect(x: 4000, y: 0, width: 10, height: 10)) == nil)
    }

    @Test func croppedRecognitionReportsDisplayCoordinates() throws {
        let context = try #require(CGContext(data: nil, width: screen.width, height: screen.height, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: screen.width, height: screen.height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 56, nil)
        let line = NSAttributedString(string: "Compose", attributes: [.init(kCTFontAttributeName as String): font])
        // Quartz draws bottom-up: y 620 is 280 pixels from the top of a 900 pixel image.
        context.textPosition = CGPoint(x: 820, y: 620)
        CTLineDraw(CTLineCreateWithAttributedString(line), context)
        let image = try #require(context.makeImage())
        let crop = Snapshot.Region(x: 700, y: 150, width: 600, height: 300)

        let part = try #require(image.cropping(to: CGRect(x: crop.x, y: crop.y, width: crop.width, height: crop.height)))
        let labels = try Snapshot(screen: screen, capture: part, readText: true, query: "compose", crop: crop)
        let label = try #require(labels.labels?.first)
        #expect((820..<1100).contains(label.x))
        #expect((220..<290).contains(label.y))
        #expect(labels.crop == crop)

        // Recognition works on a sharper capture but reports the same coordinates.
        let sharp = try #require(CGContext(data: nil, width: 1200, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        sharp.draw(part, in: CGRect(x: 0, y: 0, width: 1200, height: 600))
        let detailed = try Snapshot(screen: screen, capture: #require(sharp.makeImage()), readText: true, query: "compose", crop: crop)
        let same = try #require(detailed.labels?.first)
        #expect(abs(same.x - label.x) < 8 && abs(same.y - label.y) < 8)

        let picture = try Snapshot(screen: screen, capture: part, readText: false, crop: crop)
        #expect(picture.width == screen.width)
        let decoded = try #require(picture.image.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) })
        let size = try #require(CGImageSourceCopyPropertiesAtIndex(decoded, 0, nil) as? [CFString: Any])
        #expect(size[kCGImagePropertyPixelWidth] as? Int == 600)
        #expect(size[kCGImagePropertyPixelHeight] as? Int == 300)
    }

    @Test(arguments: ["", " ", "../Calculator", "/System/Applications/Calculator.app", "a:b", ".hidden",
                      String(repeating: "a", count: 101)])
    func appNamesCannotBePaths(_ name: String) {
        #expect(throws: Failure.self) { try AppLauncher.validate(name) }
    }

    @Test func appNamesAndBundleIdentifiersAreAccepted() throws {
        #expect(try AppLauncher.validate(" Calculator.app ") == "Calculator")
        #expect(AppLauncher.isBundleIdentifier("com.apple.calculator"))
        #expect(!AppLauncher.isBundleIdentifier("Calculator"))
        #expect(AppLauncher.same("Calculator", "calculator"))
    }
}
