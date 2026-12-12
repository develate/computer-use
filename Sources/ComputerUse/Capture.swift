import AppKit
import ScreenCaptureKit
import Vision

struct Snapshot: Encodable {
    let display: CGDirectDisplayID
    let frame: String
    let windowId: CGWindowID?
    let width: Int
    let height: Int
    /// Part of the display the image shows, in display coordinates. Absent for the whole display.
    let crop: Region?
    let image: Data?
    let labels: [Label]?

    struct Region: Encodable, Equatable {
        let x, y, width, height: Int
    }

    struct Label: Encodable {
        let text: String
        let x, y: Int

        /// `box` is normalized to the recognized image. Offsets place it on the whole display.
        init(text: String, box: CGRect, width: Int, height: Int, offsetX: Int = 0, offsetY: Int = 0) {
            self.text = String(text.prefix(256))
            x = offsetX + min(width - 1, max(0, Int(box.midX * CGFloat(width))))
            y = offsetY + min(height - 1, max(0, Int((1 - box.midY) * CGFloat(height))))
        }
    }

    init(screen: Screen, capture: CGImage, readText: Bool, query: String? = nil, crop: Region? = nil) throws {
        guard capture.width == (crop?.width ?? screen.width), capture.height == (crop?.height ?? screen.height) else {
            throw Failure("The display resolution changed. Capture the screen again.")
        }
        display = screen.display
        frame = screen.frame
        windowId = screen.target?.id
        width = screen.width
        height = screen.height
        self.crop = crop
        let picture = capture
        if readText {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .fast
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: picture).perform([request])
            let matches = (request.results ?? []).lazy.compactMap { observation -> Label? in
                guard let candidate = observation.topCandidates(1).first,
                      DesktopContext.matches(query, candidate.string) else { return nil }
                return Label(text: candidate.string, box: observation.boundingBox,
                             width: picture.width, height: picture.height,
                             offsetX: crop?.x ?? 0, offsetY: crop?.y ?? 0)
            }
            labels = Array(matches.prefix(120))
            image = nil
        } else {
            // Image tokens follow the pixel size. A lower quality only shrinks the transcript.
            guard let data = NSBitmapImageRep(cgImage: picture)
                .representation(using: .jpeg, properties: [.compressionFactor: 0.7]) else {
                throw Failure("Could not encode the captured screen.")
            }
            image = data
            labels = nil
        }
    }
}

extension Screen {
    /// A global rectangle in this display's scaled pixels, clipped to the display.
    func region(of rect: CGRect) -> Snapshot.Region? {
        let visible = rect.intersection(bounds)
        guard !visible.isEmpty else { return nil }
        let scaleX = CGFloat(width) / bounds.width
        let scaleY = CGFloat(height) / bounds.height
        let minX = max(0, Int(((visible.minX - bounds.minX) * scaleX).rounded(.down)))
        let minY = max(0, Int(((visible.minY - bounds.minY) * scaleY).rounded(.down)))
        let maxX = min(width, Int(((visible.maxX - bounds.minX) * scaleX).rounded(.up)))
        let maxY = min(height, Int(((visible.maxY - bounds.minY) * scaleY).rounded(.up)))
        guard maxX > minX, maxY > minY else { return nil }
        return Snapshot.Region(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    @MainActor func capture(readText: Bool, query: String?, window: Bool = false) async throws -> Snapshot {
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            throw Failure("Allow Screen Recording in System Settings → Privacy & Security, then restart the app and retry.")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let target = content.displays.first(where: { $0.displayID == display }) else {
            throw Failure("The requested display is unavailable. Check context for active displays.")
        }
        let config = SCStreamConfiguration()
        let filter: SCContentFilter
        var crop: Snapshot.Region?
        if window {
            guard let selected = self.target, let region = region(of: selected.bounds),
                  let match = content.windows.first(where: {
                      $0.windowID == selected.id && $0.owningApplication?.processID == selected.pid
                  }) else {
                throw Failure("The selected window is unavailable. Inspect again.")
            }
            filter = SCContentFilter(desktopIndependentWindow: match)
            config.ignoreShadowsSingleWindow = true
            config.sourceRect = selected.bounds.intersection(bounds)
                .offsetBy(dx: -selected.bounds.minX, dy: -selected.bounds.minY)
            crop = region
        } else {
            let overlays = content.windows.filter { $0.title == CursorOverlay.title }
            filter = SCContentFilter(display: target, excludingWindows: overlays)
        }
        config.width = crop?.width ?? width
        config.height = crop?.height ?? height
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard try refreshed().frame == frame else {
            throw Failure("The selected window or display changed. Capture again.")
        }
        return try Snapshot(screen: self, capture: image, readText: readText, query: query, crop: crop)
    }
}
