@testable import FabricTestDriver
import FabricTestChannel
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The driver's one screen capture, an exception the product owner approved (docs/TESTING.md section 2 "Devices"):
/// without the Screen Recording grant it answers `screenRecordingNotGranted` before it lists a window, so nothing can
/// raise the system's prompt; and it captures only a window of the platform suite's scratch bundle, never one of
/// another application or of the installed Fabric. Every test stands in for ScreenCaptureKit, so none touches the screen.
@MainActor
@Suite
struct WindowCaptureTests {
    /// Without the grant the capture answers `screenRecordingNotGranted` with the owner's one-time step, and never asks
    /// for the windows: listing them is what would make macOS prompt.
    @Test func captureWithoutTheGrantAnswersNotGrantedAndListsNothing() {
        // Arrange
        let system = StandInCaptureSystem(grant: .notGranted, windows: [StandInCaptureSystem.window(7, owner: WindowCapture.capturableOwner)])

        // Act
        let result = WindowCapture.capture(windowNumber: 7, path: "/Captures/never.png", deadline: Self.deadline, system: system)

        // Assert
        guard case .screenRecordingNotGranted(let instruction) = result else {
            Issue.record("expected screenRecordingNotGranted, got \(result)")
            return
        }
        #expect(instruction.contains("--request-screen-recording"))
        #expect(system.log.listings == 0)
        #expect(system.log.captured == [])
    }

    /// A window of any other owner (another application, the installed Fabric, written as the release identity on
    /// purpose, the driver itself, a window without an owner) is refused by name and never captured, although it is
    /// listed under the number asked for.
    @Test(arguments: ["com.apple.Safari", "app.fabric.mac", "app.fabric.mac.testdriver", nil] as [String?])
    func windowOfAnotherOwnerIsRefusedAndNeverCaptured(owner: String?) {
        // Arrange
        let system = StandInCaptureSystem(grant: .granted, windows: [StandInCaptureSystem.window(7, owner: owner)])

        // Act
        let result = WindowCapture.capture(windowNumber: 7, path: "/Captures/never.png", deadline: Self.deadline, system: system)

        // Assert
        guard case .failed(let reason) = result else {
            Issue.record("expected the window to be refused, got \(result)")
            return
        }
        #expect(reason.contains("captures only the platform suite's scratch bundle app.fabric.mac.platformtest"))
        #expect(system.log.listings == 1)
        #expect(system.log.captured == [])
    }

    /// The scratch bundle's window under the number asked for is captured into the path asked for, and no other window
    /// is.
    @Test func scratchBundlesWindowIsCapturedAlone() {
        // Arrange
        let system = StandInCaptureSystem(grant: .granted, windows: [
            StandInCaptureSystem.window(6, owner: WindowCapture.capturableOwner),
            StandInCaptureSystem.window(7, owner: WindowCapture.capturableOwner),
        ])

        // Act
        let result = WindowCapture.capture(windowNumber: 7, path: "/Captures/shell.png", deadline: Self.deadline, system: system)

        // Assert
        #expect(result == StandInCaptureSystem.captured("/Captures/shell.png"))
        #expect(system.log.captured == [CapturedWindow(number: 7, path: "/Captures/shell.png")])
    }

    /// A deadline that never passes: the stand-in answers at once, so no capture waits on it.
    private static var deadline: Deadline {
        let start = ManualTimeSource().continuous.continuousInstant
        return Deadline.after(milliseconds: 1_000, on: DeadlineClock { start })
    }
}

/// One window the stand-in captured, and where.
struct CapturedWindow: Equatable, Sendable {
    /// Its number.
    let number: Int
    /// The path it was captured into.
    let path: String
}

/// ScreenCaptureKit's stand-in: a fixed grant and window list, answering at once on the caller's thread, and a log of
/// every listing and capture asked of it.
final class StandInCaptureSystem: CaptureSystem, Sendable {
    /// What was asked of the stand-in.
    struct Log: Sendable {
        /// How many times the windows were listed.
        var listings = 0
        /// The windows captured, in order.
        var captured: [CapturedWindow] = []
    }

    /// The grant the stand-in reports.
    private let granted: ScreenRecordingTrust
    /// The windows it lists, as number and owner.
    private let windows: [(number: Int, owner: String?)]
    /// What was asked so far.
    private let asked = Mutex(Log())

    /// A stand-in reporting `grant` and listing `windows`.
    init(grant: ScreenRecordingTrust, windows: [(number: Int, owner: String?)]) {
        granted = grant
        self.windows = windows
    }

    /// A listed window, numbered and owned.
    static func window(_ number: Int, owner: String?) -> (number: Int, owner: String?) {
        (number, owner)
    }

    /// What a capture into `path` answers.
    static func captured(_ path: String) -> DriverResult {
        .captured(capture: WindowCaptureReport(path: path, pixelWidth: 2880, pixelHeight: 1800, scale: 2, frameWidth: 1440, frameHeight: 900))
    }

    /// What was asked so far.
    var log: Log {
        asked.withLock { $0 }
    }

    func grant() -> ScreenRecordingTrust {
        granted
    }

    func listWindows(_ answer: @escaping @Sendable (WindowListing) -> Void) {
        asked.withLock { $0.listings += 1 }
        answer(.listed(windows.map { listed in
            CapturableWindow(number: listed.number, owner: listed.owner) { [self] path, reply in
                asked.withLock { $0.captured.append(CapturedWindow(number: listed.number, path: path)) }
                reply(Self.captured(path))
            }
        }))
    }
}
