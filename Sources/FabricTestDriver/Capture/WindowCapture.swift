internal import AppKit
internal import CoreGraphics
internal import Foundation
internal import ImageIO
internal import ScreenCaptureKit
internal import Synchronization
internal import UniformTypeIdentifiers

/// Captures one window by its window number with ScreenCaptureKit (DESIGN.md 2.9.10, ES 1.13.7's `capture`): the
/// window alone (`SCContentFilter(desktopIndependentWindow:)`), at the display's scale, written as an sRGB PNG.
///
/// The probe shell and the production window report their window number; the driver, which holds the Screen
/// Recording grant, captures it. Waits are on ScreenCaptureKit's own answers (the window listed, the image returned),
/// bounded by the request's deadline, never a fixed sleep.
enum WindowCapture {
    /// Captures window `number` into `path`; the result names the image's pixel size.
    static func capture(windowNumber number: Int, path: String, deadline: Deadline) -> DriverResult {
        guard ScreenRecordingCheck.current() == .granted else {
            return .screenRecordingNotGranted(instruction: ScreenRecordingCheck.instruction(bundlePath: Bundle.main.bundleURL.path(percentEncoded: false)))
        }
        let box = CaptureBox()
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, error in
            guard let content else {
                box.finish(.failed(reason: "ScreenCaptureKit listed no content: \(String(describing: error))"))
                return
            }
            guard let window = content.windows.first(where: { Int($0.windowID) == number }) else {
                box.finish(.notFound(what: "window \(number) among the \(content.windows.count) windows"))
                return
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let configuration = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            configuration.width = Int((window.frame.width * scale).rounded())
            configuration.height = Int((window.frame.height * scale).rounded())
            configuration.showsCursor = false
            CaptureColourIsland.deliverSRGB(configuration)
            configuration.ignoreShadowsSingleWindow = true
            let frame = window.frame
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, error in
                guard let image else {
                    box.finish(.failed(reason: "the capture returned no image: \(String(describing: error))"))
                    return
                }
                box.finish(write(image, to: path, windowFrame: frame, scale: scale))
            }
        }
        return deadline.poll { box.result } ?? .timedOut(stage: "capturing window \(number)")
    }

    /// Writes `image` as a PNG at `path`.
    nonisolated private static func write(_ image: CGImage, to path: String, windowFrame: CGRect, scale: CGFloat) -> DriverResult {
        let url = URL(filePath: path)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return .failed(reason: "cannot write \(path)")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            return .failed(reason: "cannot finish \(path)")
        }
        return .captured(
            capture: WindowCaptureReport(
                path: path, pixelWidth: image.width, pixelHeight: image.height, scale: Double(scale),
                frameWidth: Double(windowFrame.width), frameHeight: Double(windowFrame.height)))
    }
}

/// Carries ScreenCaptureKit's answer from its queue to the driver's main thread.
private final class CaptureBox: Sendable {
    /// The answer once it arrives.
    private let stored = Mutex<DriverResult?>(nil)

    /// The answer, or nil while it is still coming.
    var result: DriverResult? {
        stored.withLock { $0 }
    }

    /// Stores the answer.
    nonisolated func finish(_ result: DriverResult) {
        stored.withLock { $0 = result }
    }
}
