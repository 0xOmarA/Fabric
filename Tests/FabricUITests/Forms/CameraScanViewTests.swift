import AppKit
import FabricCallMedia
import class FabricComponents.CameraScanHostView
import struct FabricComponents.CameraScanView
import Synchronization
import SwiftUI
import Testing

@testable import FabricUI

/// The verification sheet's camera (ES 1.8.11, E5): the scan view opens the camera of the parts it is given, so a test
/// that opens it gets a scripted camera and never the Mac's or a permission prompt; and the Mac's own camera stands
/// behind the device gate, refused in this test process before its access is read.
@MainActor
struct CameraScanViewTests {
    /// The scan view, once laid out, starts one scan of the cameras it was given in its own view; the first code the
    /// camera sees reaches `found`, a failure reaches `failed`.
    @Test func scanViewScansWithTheCamerasItIsGiven() throws {
        // Arrange
        let cameras = ScriptedCameras()
        let reports = ScanReports()
        let host = NSHostingView(
            rootView: CameraScanView(cameras: cameras, found: { reports.found.append($0) }, failed: { reports.failures.append($0) }))
        host.frame = CGRect(x: 0, y: 0, width: 320, height: 240)

        // Act
        host.layoutSubtreeIfNeeded()
        let scan = try #require(cameras.scans.first)
        scan.found([1, 2, 3])
        scan.failed(.unavailable)

        // Assert
        #expect(cameras.scans.count == 1)
        #expect(scan.view is CameraScanHostView)
        #expect(reports.found == [[1, 2, 3]])
        #expect(reports.failures == [.unavailable])
    }

    /// The Mac's camera in this test process: the scan is refused with `outsideTheBundledApp` before the camera's
    /// access is read or asked for, and counted.
    @Test func macsCameraIsRefusedInATestProcessBeforeItsAccessIsRead() {
        // Arrange
        let access = CountedAccess()
        let cameras = SystemQRCodeCameras(access: access)
        let reports = ScanReports()

        // Act
        let scan = cameras.scan(in: NSView(), found: { _ in }, failed: { reports.failures.append($0) })
        scan.stop()

        // Assert
        #expect(cameras.devices == .refused)
        #expect(cameras.refusedScans == 1)
        #expect(reports.failures == [.outsideTheBundledApp])
        #expect(access.questions == 0)
    }

    /// A Mac without a camera, a suite bundle's: every scan reports `unavailable` at once.
    @Test func absentCameraReportsUnavailable() {
        // Arrange
        let cameras = AbsentQRCodeCameras()
        let reports = ScanReports()

        // Act
        _ = cameras.scan(in: NSView(), found: { _ in }, failed: { reports.failures.append($0) })

        // Assert
        #expect(cameras.scans == 1)
        #expect(reports.failures == [.unavailable])
    }
}

/// What a scan reported, in order.
@MainActor
private final class ScanReports {
    /// The codes found.
    var found: [[UInt8]] = []
    /// The failures.
    var failures: [CameraScanFailure] = []
}

/// A camera the test drives: each scan is recorded with its view and handlers.
@MainActor
private final class ScriptedCameras: QRCodeCameras {
    /// The scans started, in order.
    private(set) var scans: [ScriptedScan] = []

    /// Records a scan.
    func scan(
        in view: NSView, found: @escaping @MainActor ([UInt8]) -> Void, failed: @escaping @MainActor (CameraScanFailure) -> Void
    ) -> any QRCodeScan {
        let scan = ScriptedScan(view: view, found: found, failed: failed)
        scans.append(scan)
        return scan
    }
}

/// One scripted scan.
@MainActor
private final class ScriptedScan: QRCodeScan {
    /// The view it shows in.
    let view: NSView
    /// Receives a code.
    let found: @MainActor ([UInt8]) -> Void
    /// Receives a failure.
    let failed: @MainActor (CameraScanFailure) -> Void

    /// A scan in `view` reporting to these handlers.
    init(view: NSView, found: @escaping @MainActor ([UInt8]) -> Void, failed: @escaping @MainActor (CameraScanFailure) -> Void) {
        self.view = view
        self.found = found
        self.failed = failed
    }

    /// Nothing to stop.
    func stop() {}
}

/// Capture access that counts every question and denies everything, so a refusal before it shows as no question and
/// a missing gate never reaches a camera.
private final class CountedAccess: CaptureAccessProvider {
    /// Questions asked.
    private let count = Mutex(0)

    /// The number of questions asked so far.
    var questions: Int {
        count.withLock { $0 }
    }

    /// Counts and answers absent.
    func presence(of device: CaptureDevice) -> DevicePresence {
        count.withLock { $0 += 1 }
        return .absent
    }

    /// Counts and answers denied.
    func authorization(for device: CaptureDevice) -> CaptureAuthorization {
        count.withLock { $0 += 1 }
        return .denied
    }

    /// Counts and denies.
    func requestAccess(for device: CaptureDevice) async -> AccessAnswer {
        count.withLock { $0 += 1 }
        return .denied
    }
}
