import FabricCore
import FabricE2EE
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Settings › Accounts › Devices through the app as it ships (PLAN W15.2; trace row CAP-account-management; ES 1.8.11,
/// 1.4.5): the list is what tuwunel's `GET /devices` holds, a rename reaches the server's device, and a sign-out ends
/// the other device's session at tuwunel, where its nio client's token stops working.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DevicesCapabilityTests {
    /// Alice has a phone (a nio device) besides the Mac: the Devices card lists every device tuwunel lists, This Mac
    /// first; renaming the phone renames it at tuwunel and in the card; signing it out (confirmed, with her password at
    /// the authentication sheet) removes it at tuwunel, nio's next sync is refused, and the card no longer lists it.
    @Test(arguments: HomeserverKind.allCases) func devicesListRenamesAndSignsOutAnotherDevice(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let phone = try await peers.anotherDevice(of: alice)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let mac = try app.device
            let pane = try await app.devicesPane()
            let listed = app.listedDevices(pane)
            let atTuwunel = try await scenario.server.namedDevices(of: alice)

            // Act
            await app.act { pane.rename(phone.device, to: "Alice's phone") }
            try await app.settle("the rename read back") { pane.state.notice == .renamed }
            let renamedAtTuwunel = try await scenario.server.namedDevices(of: alice).first { $0.id == phone.device }
            let renamedInCard = app.listedDevices(pane).first { $0.id == phone.device }
            await app.act { pane.requestSignOut(of: [phone.device]) }
            await app.act { pane.confirmSignOut() }
            try await app.answerPasswordStage(with: alice.password)
            try await app.settle("the sign-out ended and the list read again") {
                if pane.state.notice == .signedOut(count: 1), case .listed = pane.state.listing { true } else { false }
            }
            let afterAtTuwunel = try await scenario.server.namedDevices(of: alice).map(\.id)
            let refusal = await phone.syncRefusal()

            // Assert
            #expect(listed.first?.id == mac)
            #expect(listed.first?.isCurrent == true)
            #expect(Set(listed.map(\.id)) == Set(atTuwunel.map(\.id)))
            #expect(listed.contains { $0.id == phone.device && !$0.isCurrent })
            #expect(renamedAtTuwunel?.name == "Alice's phone")
            #expect(renamedInCard?.name?.revealForDisplay() == "Alice's phone")
            #expect(!afterAtTuwunel.contains(phone.device))
            #expect(afterAtTuwunel.contains(mac))
            #expect(refusal?.contains("M_UNKNOWN_TOKEN") == true)
            #expect(Set(app.listedDevices(pane).map(\.id)) == Set(afterAtTuwunel))
        }
    }

    /// The Devices card's seal (3.14.13, 3.24.3) shows for a device the account cross-signed: This Mac once its own
    /// identity signed it, and not Alice's phone, a nio device that never was.
    @Test func theSealShowsOnlyForADeviceTheAccountCrossSigned() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let phone = try await peers.anotherDevice(of: alice)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            let mac = try app.device

            // Act
            let pane = try await app.devicesPane()
            let listed = app.listedDevices(pane)

            // Assert
            #expect(listed.first { $0.id == mac }?.isVerified == true, "\(listed)")
            #expect(listed.first { $0.id == phone.device }?.isVerified == false, "\(listed)")
        }
    }
}
