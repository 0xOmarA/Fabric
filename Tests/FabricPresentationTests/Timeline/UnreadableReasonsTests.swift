import FabricE2EE
@testable import FabricPresentation
import Testing

/// What a sent message's menu says of one person's devices that did not get its key (DESIGN 3.12, C48), with and without
/// every device in force in the conversation (EI 1.18's fourth choice).
struct UnreadableReasonsTests {
    /// One person had two devices refused as unverified and one without a channel. Under the other choices the menu names
    /// both reasons; with every device in force it names only the missing channel, since the refused devices are owed
    /// the key from the message they were refused; a person whose only refusals were unverified is not named at all.
    @Test func everyDeviceSilencesTheUnverifiedReasonsAndKeepsTheOthers() {
        // Arrange
        let refusals: [KeyRefusalReason] = [.deviceNotVerified, .noChannelYet, .deviceNotVerified]
        let onlyUnverified: [KeyRefusalReason] = [.ownerNotVerified, .ownerHasNoIdentity, .recordedBeforeReasons]

        // Act
        let otherwise = UnreadableDevicesRead.reasons(refusals, everyDevice: false)
        let everyDevice = UnreadableDevicesRead.reasons(refusals, everyDevice: true)
        let silenced = UnreadableDevicesRead.reasons(onlyUnverified, everyDevice: true)

        // Assert
        #expect(otherwise == [.unsignedDevices(2), .unreachable(1)])
        #expect(everyDevice == [.unreachable(1)])
        #expect(silenced.isEmpty)
    }
}
