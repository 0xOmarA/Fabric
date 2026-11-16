import FabricAppRole
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Who among the account's other devices the Mac as it ships hands its secrets to, on tuwunel and on Synapse (C64,
/// EI 1.24): the honest paths beside `OwnDeviceTrustRelayTests`, where the server is scripted. The Mac sets up the
/// account's identity itself when it signs in, so it holds the master key. Its user verifies a phone (a nio client of the
/// same account) by comparing numbers, and the Mac signs it; a tablet logs in and is never verified. Both ask the Mac for
/// the self-signing key over real to-device messages: the phone receives, over nio's Olm, the very key the Mac holds, and
/// the tablet receives nothing once the Mac has decided its request.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct OwnDeviceSecretsCapabilityTests {
    /// The secret both devices ask for.
    static let secret = "m.cross_signing.self_signing"

    /// A device the user verified gets the secret; one nobody verified gets none.
    @Test(arguments: HomeserverKind.allCases)
    func aVerifiedOwnDeviceGetsTheSecretAndAnUnverifiedOneGetsNone(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle(identity: "This Mac's keys published") { $0 == .verified }
            let mac = try app.device
            let phone = try await peers.anotherDevice(of: alice)
            _ = try await phone.track(alice.userID)
            let txn = try await phone.startSas(with: alice.userID, device: mac)
            let sheet = try await app.settle(sheet: "the phone's request") { $0 == .incomingRequest }
            await app.press(.accept, on: sheet)
            try await app.settle(sheet: "the accept sent") { $0 == .negotiating }
            try await phone.stepSas()
            try await app.settle(sheet: "the numbers shown") { if case .comparing = $0 { true } else { false } }
            try await phone.stepSas()
            try await phone.confirmSas(txn)
            try await app.settleTheirMac(on: sheet)
            await app.press(.confirmSas, on: sheet)
            try await app.settle(sheet: "the phone verified") { if case .finished(.verified) = $0 { true } else { false } }
            let tablet = try await peers.anotherDevice(of: alice)

            // Act
            let phoneAsks = try await Self.ask(from: phone, mac: mac)
            let tabletAsks = try await Self.ask(from: tablet, mac: mac)
            var phoneGot: String?
            try await app.settle("the secret at the phone", untilAsync: { @MainActor in
                phoneGot = try? await Self.received(phoneAsks, at: phone)
                return phoneGot != nil
            })
            try await app.settle("the tablet's request decided", untilAsync: { @MainActor in
                (try? await Self.refused(app)) == 1
            })
            let tabletGot = try await Self.received(tabletAsks, at: tablet)
            let held = try await Self.heldSelfSigning(app)

            // Assert
            #expect(phoneGot != nil)
            #expect(phoneGot == held)
            #expect(tabletGot == nil)
        }
    }

    /// `peer` asks `mac` of its user for the self-signing key; the request's ID.
    private static func ask(from peer: SecurityPeer, mac: DeviceId) async throws -> String {
        let result = try await peer.nio.peer.send(
            "ext_ei_secret_request", ["name": .string(secret), "user": .string(peer.user.rawValue), "device": .string(mac.rawValue)])
        return try SecurityDecoding.decoded("the request's ID") { () throws(JSONDecodingError) in try result.decode(String.self, at: "request_id") }
    }

    /// The secret `peer` received answering `request`, after one sync; nil while none arrived.
    private static func received(_ request: String, at peer: SecurityPeer) async throws -> String? {
        let result = try await peer.nio.peer.send("ext_ei_secret_received", ["request_id": .string(request)])
        return try SecurityDecoding.decoded("the received secret") { () throws(JSONDecodingError) in
            try result.decode(Bool.self, at: "received") ? try result.decode(String.self, at: "secret") : nil
        }
    }

    /// The requests the Mac refused.
    private static func refused(_ app: CapabilityApp) async throws -> Int64 {
        let readers = try app.session.surface.readers
        return try await readers.read { snapshot throws(StoreFailure) -> Int64 in try IncomingRequestStore.count(in: .refused, in: snapshot) }.value
    }

    /// The self-signing key the Mac holds, as `m.secret.send` carries it (its seed, unpadded Base64).
    private static func heldSelfSigning(_ app: CapabilityApp) async throws -> String? {
        let readers = try app.session.surface.readers
        return try await readers.read { snapshot throws(StoreFailure) -> String? in
            guard case .found(let key) = try PrivateKeyStore.key(.selfSigning, in: snapshot) else {
                return nil
            }
            return key.material.secret.withSecretBytes { Base64.encode($0) }
        }.value
    }
}
