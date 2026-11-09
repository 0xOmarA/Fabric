@testable import FabricAppRole
import FabricCallMedia
import Testing

/// The shipping app's alert sounds sit behind the process's device gate (ES 1.6.6, E5): in this test process, which is
/// not the shipping app, they reach no output, record what they refused, and a composition handed the shipping app's
/// devices through the production launch options gets those gated sounds, so no test beeps through the Mac's speakers
/// whichever devices it was given.
@MainActor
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
}

/// The sounds that reached an alert output, in order.
@MainActor
private final class ReachedOutput {
    /// The sounds so far.
    var reached: [AlertSound] = []
}
