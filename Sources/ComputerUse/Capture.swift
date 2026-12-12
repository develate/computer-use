import AppKit
import ScreenCaptureKit
import Vision

struct Snapshot: Encodable {
    let display: CGDirectDisplayID
    let frame: String
    let width: Int
    let height: Int
    let image: Data?
    let labels: [Label]?

    struct Label: Encodable {
        let text: String
        let x, y: Int

        init(text: String, box: CGRect, width: Int, height: Int) {
            self.text = String(text.prefix(256))
            x = min(width - 1, max(0, Int(box.midX * CGFloat(width))))
            y = min(height - 1, max(0, Int((1 - box.midY) * CGFloat(height))))
        }
    }

    init(screen: Screen, capture: CGImage, readText: Bool, query: String? = nil) throws {
        guard capture.width == screen.width, capture.height == screen.height else {
            throw Failure("The display resolution changed. Capture the screen again.")
        }
        display = screen.display
        frame = screen.frame
        width = screen.width
        height = screen.height
        if readText {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .fast
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: capture).perform([request])
            let matches = (request.results ?? []).lazy.compactMap { observation -> Label? in
                guard let candidate = observation.topCandidates(1).first,
                      DesktopContext.matches(query, candidate.string) else { return nil }
                return Label(text: candidate.string, box: observation.boundingBox,
                             width: capture.width, height: capture.height)
            }
            labels = Array(matches.prefix(120))
            image = nil
        } else {
            guard let data = NSBitmapImageRep(cgImage: capture)
                .representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
                throw Failure("Could not encode the captured screen.")
            }
            image = data
            labels = nil
        }
    }
}

extension Screen {
    @MainActor func capture(readText: Bool, query: String?) async throws -> Snapshot {
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            throw Failure("Allow Screen Recording in System Settings → Privacy & Security, then restart the app and retry.")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let target = content.displays.first(where: { $0.displayID == display }) else {
            throw Failure("The requested display is unavailable. Check context for active displays.")
        }
        let overlays = content.windows.filter { $0.title == CursorOverlay.title }
        let filter = SCContentFilter(display: target, excludingWindows: overlays)
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.showsCursor = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard try self == Screen.current(display) else {
            throw Failure("The foreground app or display changed. Capture again.")
        }
        return try Snapshot(screen: self, capture: image, readText: readText, query: query)
    }
}
