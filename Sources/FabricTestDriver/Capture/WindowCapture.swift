internal import AppKit
internal import CoreGraphics
internal import FabricTestChannel
internal import Foundation
internal import ImageIO
internal import ScreenCaptureKit
internal import Synchronization
internal import UniformTypeIdentifiers

/// Captures one window by its window number with ScreenCaptureKit (DESIGN.md 2.9.10, ES 1.13.7's `capture`): the
/// window alone (`SCContentFilter(desktopIndependentWindow:)`), at the display's scale, written as an sRGB PNG.
///
/// The probe shell reports its window number; the driver, which holds the Screen Recording grant, captures it. This is
/// the one screen capture of Fabric's test tooling, an exception the product owner approved (docs/TESTING.md section 2
/// "Devices"): it runs only in the opt-in `platform` suite, captures only a window of the platform suite's scratch
/// bundle (`capturableOwner`), never the screen, another application or the installed Fabric, and never asks for the
/// grant: without it the answer is `screenRecordingNotGranted` before ScreenCaptureKit is touched, so no prompt shows.
/// Waits are on ScreenCaptureKit's own answers (the window listed, the image returned), bounded by the request's
/// deadline, never a fixed sleep.
enum WindowCapture {
    /// The bundle identifier of the only application whose windows the driver captures: the platform suite's scratch
    /// bundle (`ScratchBundle.identifier` in Tests/Platform), which runs the glass probe shell.
    nonisolated static let capturableOwner = "app.fabric.mac.platformtest"

    /// Captures window `number` into `path`; the result names the image's pixel size.
    static func capture(windowNumber number: Int, path: String, deadline: Deadline) -> DriverResult {
        capture(windowNumber: number, path: path, deadline: deadline, system: ScreenCaptureKitSystem())
    }

    /// Captures window `number` into `path` through `system`: refuses before listing anything without the grant, and
    /// refuses a window `capturableOwner` does not own before capturing anything.
    static func capture(windowNumber number: Int, path: String, deadline: Deadline, system: some CaptureSystem) -> DriverResult {
        guard system.grant() == .granted else {
            return .screenRecordingNotGranted(instruction: ScreenRecordingCheck.instruction(bundlePath: Bundle.main.bundleURL.path(percentEncoded: false)))
        }
        let box = CaptureBox()
        system.listWindows { listing in
            box.finish(choose(number, from: listing, path: path, box: box))
        }
        return deadline.poll { box.result } ?? .timedOut(stage: "capturing window \(number)")
    }

    /// The answer to a listing: window `number` captured into `path` when `capturableOwner` owns it (its image answers
    /// `box` later, so this returns nil), otherwise why nothing was captured.
    nonisolated private static func choose(_ number: Int, from listing: WindowListing, path: String, box: CaptureBox) -> DriverResult? {
        switch listing {
        case .failed(let reason):
            return .failed(reason: "ScreenCaptureKit listed no content: \(reason)")
        case .listed(let windows):
            guard let window = windows.first(where: { $0.number == number }) else {
                return .notFound(what: "window \(number) among the \(windows.count) windows")
            }
            guard window.owner == capturableOwner else {
                return .failed(
                    reason: "window \(number) belongs to \(window.owner ?? "no application"); the driver captures only the "
                        + "platform suite's scratch bundle \(capturableOwner), never the screen or another application")
            }
            window.capture(path) { box.finish($0) }
            return nil
        }
    }
}

/// What a capture asks of the system: the grant and the windows, each window with its own capture. The driver's is
/// `ScreenCaptureKitSystem`; its tests stand in for it, so no test of the driver touches the screen.
protocol CaptureSystem {
    /// The Screen Recording grant now, without a prompt.
    func grant() -> ScreenRecordingTrust
    /// Lists the windows, answering once on any queue.
    func listWindows(_ answer: @escaping @Sendable (WindowListing) -> Void)
}

/// The windows a listing found, or why it found none.
nonisolated enum WindowListing {
    /// The windows, on screen or not.
    case listed([CapturableWindow])
    /// The listing failed.
    case failed(String)
}

/// One listed window: its number, the bundle identifier of the application that owns it, and its capture into a path,
/// answering once on any queue.
nonisolated struct CapturableWindow {
    /// The window number.
    let number: Int
    /// The owning application's bundle identifier, nil when the system names none.
    let owner: String?
    /// Captures the window alone into the PNG at the path and answers with the result.
    let capture: (_ path: String, _ answer: @escaping @Sendable (DriverResult) -> Void) -> Void
}

/// ScreenCaptureKit: the grant from `CGPreflightScreenCaptureAccess` (never a prompt), the windows from
/// `SCShareableContent`, and one window alone from `SCScreenshotManager`.
struct ScreenCaptureKitSystem: CaptureSystem {
    /// The grant from `CGPreflightScreenCaptureAccess`, which never prompts.
    func grant() -> ScreenRecordingTrust {
        ScreenRecordingCheck.current()
    }

    /// Every window `SCShareableContent` lists, on screen or not, each with its owner's bundle identifier.
    func listWindows(_ answer: @escaping @Sendable (WindowListing) -> Void) {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, error in
            guard let content else {
                answer(.failed(String(describing: error)))
                return
            }
            answer(.listed(content.windows.map(Self.capturable)))
        }
    }

    /// `window` as the capture sees it.
    nonisolated private static func capturable(_ window: SCWindow) -> CapturableWindow {
        CapturableWindow(number: Int(window.windowID), owner: window.owningApplication?.bundleIdentifier) { path, answer in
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
                    answer(.failed(reason: "the capture returned no image: \(String(describing: error))"))
                    return
                }
                answer(write(image, to: path, windowFrame: frame, scale: scale))
            }
        }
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

    /// Stores the answer; nil (still coming) leaves the box as it is.
    nonisolated func finish(_ result: DriverResult?) {
        guard let result else {
            return
        }
        stored.withLock { $0 = $0 ?? result }
    }
}
