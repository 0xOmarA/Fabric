import FabricCore
import FabricE2EE
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Device verification through the app as it ships (PLAN W15.2; trace row CAP-verification; EI 1.24, ES 1.8.11):
/// another person's nio device starts a short-authentication-string verification of Alice's Mac over tuwunel, the
/// window opens its verification sheet by itself, and Alice answers it there.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DeviceVerificationCapabilityTests {
    /// Bob's nio starts its SAS with Alice's Mac: the window opens the incoming request's sheet; Alice accepts, the
    /// sheet shows the same three numbers nio shows, nio confirms first and its MAC reaches the Mac while the sheet still
    /// compares, then Alice confirms, and the sheet ends verified naming Bob's device, while nio's own SAS checked the
    /// Mac's MAC and marked the Mac's device verified.
    @Test func deviceVerificationWithNioComparesNumbersAndVerifiesBothSides() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Keys", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle(identity: "This Mac's keys published") { $0 == .verified }
            let mac = try app.device
            let devices = try await bob.track(alice.userID)

            // Act
            let txn = try await bob.startSas(with: alice.userID, device: mac)
            let sheet = try await app.settle(sheet: "the incoming request's sheet") { $0 == .incomingRequest }
            await app.press(.accept, on: sheet)
            try await app.settle(sheet: "the accept sent") { $0 == .negotiating }
            try await bob.stepSas()
            try await app.settle(sheet: "the numbers shown") { if case .comparing = $0 { true } else { false } }
            try await bob.stepSas()
            guard case .comparing(let comparison) = sheet.state.step else {
                Issue.record("the sheet left the comparison: \(sheet.state.step)")
                return
            }
            let nioNumbers = try await bob.sasNumbers(txn)
            try await bob.confirmSas(txn)
            try await app.settleTheirMac(on: sheet)
            await app.press(.confirmSas, on: sheet)
            try await app.settle(sheet: "the verification finished") { if case .finished = $0 { true } else { false } }
            try await bob.stepSas()
            let nio = try await bob.sasState(txn)

            // Assert
            #expect(devices.contains(mac))
            #expect(comparison.numbers == nioNumbers)
            #expect(comparison.numbers.count == 3)
            #expect(nio == NioSasState(verified: true, canceled: false, deviceVerified: true))
            guard case .finished(.verified(let subjects)) = sheet.state.step else {
                Issue.record("the sheet did not end verified: \(sheet.state.step)")
                return
            }
            #expect(subjects.user == bob.user)
            #expect(subjects.device == bob.device)
            #expect(subjects.masterKey == nil)
        }
    }
}
