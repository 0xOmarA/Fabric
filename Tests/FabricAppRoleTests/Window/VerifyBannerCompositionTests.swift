import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricUI
import Testing

/// The foot's Verify… on an unverified Mac (DESIGN 3.14.11, A150): it asks how over the window where it was pressed,
/// as Settings' Verify This Mac… does, whenever This Mac's row would.
@MainActor
struct VerifyBannerCompositionTests {
    /// With another device that can verify this Mac, Verify… asks with This Mac's own choices; while the overview is not
    /// read, or nothing can verify this Mac, it asks nothing and the reminder goes to Settings.
    @Test func verifyAsksWithThisMacsOwnChoices() throws {
        // Arrange
        let phone = try DeviceId("PHONE")
        let verifiable = SecurityOverview(
            identity: .thisDeviceUnverified(VerificationOptions(verifiers: [phone], recovery: .configured)), recovery: .loaded(.configured),
            keyStorage: .consistent, flows: [], verifiers: [phone])
        let alone = SecurityOverview(
            identity: .thisDeviceUnverified(VerificationOptions(verifiers: [], recovery: .configured)), recovery: .loaded(.configured),
            keyStorage: .consistent, flows: [])

        // Act
        let asked = MainWindowController.verifyThisMacChoices(verifiable)
        let unread = MainWindowController.verifyThisMacChoices(nil)
        let noDevice = MainWindowController.verifyThisMacChoices(alone)

        // Assert
        #expect(asked == VerifyThisMacChoices(anotherDevice: true, recoveryKey: true))
        #expect(unread == nil)
        #expect(noDevice == nil)
    }
}
