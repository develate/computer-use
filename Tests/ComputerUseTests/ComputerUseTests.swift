import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import ComputerUse

struct ComputerUseTests {
    private let screen: Screen

    init() throws {
        screen = try Screen(display: 1, bounds: CGRect(x: 0, y: 0, width: 2880, height: 1800), application: 42)
    }

    private func input(_ fields: String) throws -> Input {
        let data = Data(#"{"frame":"1-0,0-2880x1800-42",\#(fields)}"#.utf8)
        return try JSONDecoder().decode(Request.self, from: data).input(on: screen)
    }

    @Test func scaledCoordinatesAndRecognitionUseTheSameTopLeftOrigin() throws {
        #expect(screen.width == 1440)
        #expect(screen.height == 900)
        let label = Snapshot.Label(text: "OK", box: CGRect(x: 0.4, y: 0.7, width: 0.2, height: 0.1),
                                   width: screen.width, height: screen.height)
        #expect(try screen.point(label.x, label.y) == CGPoint(x: 1440, y: 450))
        let portrait = try Screen(display: 2, bounds: CGRect(x: 0, y: 0, width: 900, height: 1800), application: 42)
        #expect(portrait.width == 720)
        #expect(portrait.height == 1440)
    }

    @Test(arguments: [
        #""action":"click","x":-1,"y":0"#, #""action":"move","x":0,"y":900"#,
        #""action":"drag","x":0,"y":0,"endX":1440,"endY":0"#, #""action":"right_click","x":5"#,
        #""action":"key","key":"cmd+cmd+k""#, #""action":"key","key":"exec""#,
        #""action":"scroll","x":0,"y":0,"lines":51"#, #""action":"type","text":"""#,
        #""action":"type","text":"\u0000""#,
    ])
    func invalidGesturesAreRejectedBeforePosting(_ fields: String) {
        #expect(throws: Failure.self) { try input(fields) }
    }

    @Test func staleForegroundAndDisplayAreRejected() throws {
        for frame in ["1-0,0-2880x1800-43", "1-0,0-1280x720-42", ""] {
            let request = try JSONDecoder().decode(Request.self, from: Data(#"{"action":"key","frame":"\#(frame)","key":"enter"}"#.utf8))
            #expect(throws: Failure.self) { try request.input(on: screen) }
        }
    }

    @Test func clickCountsAndDragRelease() throws {
        let clicks = try input(#""action":"double_click","x":12,"y":25"#).events().map(\.event)
        #expect(clicks.map(\.type) == [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp])
        #expect(clicks.map { $0.getIntegerValueField(.mouseEventClickState) } == [0, 1, 1, 2, 2])
        let drag = try input(#""action":"drag","x":0,"y":0,"endX":10,"endY":20"#).events()
        #expect(drag.last?.event.type == .leftMouseUp)
        #expect(drag.last?.event.location == CGPoint(x: 20, y: 40))
        let scroll = try input(#""action":"scroll","x":8,"y":9,"lines":4"#).events()
        #expect(scroll.last?.event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -4)
    }

    @Test func keyboardEventsPreserveUnicodeAndReleaseKeys() throws {
        let keys = try input(#""action":"key","key":"cmd+shift+s""#).events().map(\.event)
        #expect(keys.map(\.type) == [.keyDown, .keyUp])
        #expect(keys[0].flags == [.maskCommand, .maskShift])
        let text = try input(#""action":"type","text":"1234567890123456789😀é""#).events()
        var parts: [String] = []
        for (event, _) in text where event.type == .keyDown {
            var chars = [UniChar](repeating: 0, count: 20)
            var length = 0
            event.keyboardGetUnicodeString(maxStringLength: 20, actualStringLength: &length, unicodeString: &chars)
            parts.append(String(decoding: chars.prefix(length), as: UTF16.self))
        }
        #expect(parts == ["1234567890123456789", "😀é"])
        // A partly typed text reports its progress, which needs the length alone.
        var length = 0
        text[1].event.keyboardGetUnicodeString(maxStringLength: 0, actualStringLength: &length, unicodeString: nil)
        #expect(length == 19)
    }

    @Test func textRecognitionFiltersSyntheticLabelsOnDevice() throws {
        let context = try #require(CGContext(data: nil, width: screen.width, height: screen.height, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: screen.width, height: screen.height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 56, nil)
        for (text, y) in [("Compose", 620), ("Cancel", 280)] {
            let line = NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font])
            context.textPosition = CGPoint(x: 320, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(line), context)
        }

        let image = try #require(context.makeImage())
        let result = try Snapshot(screen: screen, capture: image, readText: true, query: "compo")
        #expect(result.image == nil)
        #expect(result.display == 1)
        #expect(result.labels?.count == 1)
        let label = try #require(result.labels?.first)
        #expect((320..<600).contains(label.x))
        #expect((200..<300).contains(label.y))
    }

    @Test func jpegIsReturnedInMemory() throws {
        let context = try #require(CGContext(data: nil, width: 1440, height: 900, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        let snapshot = try Snapshot(screen: screen, capture: image, readText: false)
        #expect(snapshot.image?.starts(with: [0xff, 0xd8]) == true)
        #expect(snapshot.labels == nil)
        #expect(snapshot.frame == "1-0,0-2880x1800-42")
    }
}
