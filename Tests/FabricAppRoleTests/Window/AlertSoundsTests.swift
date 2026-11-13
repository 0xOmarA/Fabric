@testable import FabricAppRole
import FabricCallMedia
import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The shipping app's alert sounds sit behind the process's device gate (ES 1.6.6, E5): in this test process, which is
/// not the shipping app, they reach no output, record what they refused, and a composition handed the shipping app's
/// devices through the production launch options gets those gated sounds, so no test beeps through the Mac's speakers
/// whichever devices it was given.
@MainActor
@Suite(.scratchDirectory)
struct AlertSoundsTests {
    /// The shipping app's alert sounds, built in this test process over an output that records what reached it, refuse
    /// every sound: none reaches the output, and each is recorded as refused, in order.
    @Test func shippingAppsAlertSoundsReachNoOutputInATestProcess() {
        // Arrange
        let output = ReachedOutput()
        let sounds = SystemAlertSounds { output.reached.append($0) }

        // Act
        sounds.play(.beep)
        sounds.play(.beep)

        // Assert
        #expect(sounds.devices == .refused)
        #expect(output.reached.isEmpty)
        #expect(sounds.refused == [.beep, .beep])
    }

    /// The production launch options' devices, which a composition gets from `AppLaunchOptions.read` on a bundle
    /// without the suite key, give the shipping app's alert sounds, and in this test process those stand refused before
    /// anything plays.
    @Test func productionDevicesGiveGatedAlertSoundsInATestProcess() {
        // Arrange
        let devices = AppLaunchOptions.production.devices

        // Act
        let sounds = devices.alertSounds() as? SystemAlertSounds

        // Assert
        #expect(sounds?.devices == .refused)
        #expect(sounds?.refused == [])
    }

    /// The production composition passes its parts explicitly (`InterfaceParts` has no default for them, so a
    /// composition that leaves one out does not compile): the shipping app's devices give the real alert sounds and the
    /// Mac's capture parts, both behind the gate, and a suite bundle's the silent ones. Built here, nothing plays or opens.
    @Test func productionCompositionTakesTheRealSoundsAndCaptureParts() throws {
        // Arrange
        let time = ManualTimeSource().timeSource

        // Act
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "sounds-paths"))
        let shipping = InterfaceParts.production(
            recording: LoggedLaunchRecording(), frames: DisplayLinkFrames(), time: time, devices: .system, paths: paths)
        let suite = InterfaceParts.production(recording: LoggedLaunchRecording(), frames: DisplayLinkFrames(), time: time, devices: .silent, paths: paths)

        // Assert
        #expect((shipping.sounds as? SystemAlertSounds)?.devices == .refused)
        #expect(shipping.capture.cameras is SystemCameras)
        #expect(shipping.capture.access is SystemCaptureAccess)
        #expect((shipping.capture.qrCameras as? SystemQRCodeCameras)?.devices == .refused)
        #expect(suite.sounds is SilentAlertSounds)
        #expect(suite.capture.cameras is NoCameras)
        #expect(suite.capture.access is NoCaptureAccess)
        #expect(suite.capture.qrCameras is AbsentQRCodeCameras)
    }
}

/// The sounds that reached an alert output, in order.
@MainActor
private final class ReachedOutput {
    /// The sounds so far.
    var reached: [AlertSound] = []
}
