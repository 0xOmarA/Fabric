import FabricAPI
import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Testing

/// A request-less start accepted before its device's keys are listed goes out once the account's own device query
/// answers them, through the production composition (EI 1.24, 1.14): the start reaches the verification service the
/// runtime's `OwnerAssembly` composed, the user's Accept goes through the account runtime's inbox submitter and importer,
/// and the runtime's intent engine runs `e2ee.queryKeys` against a `MemoryHomeserver` that holds every request until
/// the test answers it, its `Date` the instant the launch gives the account's homeserver clock. A composition whose query
/// kind does not tell the verification service of its answers leaves the accept held for good; one that fails the accept
/// at once sends a cancel instead.
@Suite(.scratchDirectory)
struct HeldVerificationAcceptRuntimeTests {
    /// Bob, whose device starts the verification.
    static let bob = try! UserId("@bob:fabric.test")
    /// Bob's laptop.
    static let bobLaptop = try! DeviceId("BOBLAPTOP")
    /// `POST /keys/query`.
    static let query = RequestPattern(.post, "/_matrix/client/v3/keys/query")
    /// Every `m.key.verification.accept` sent to a device.
    static let accept = RequestPattern(.put, pathPrefix: "/_matrix/client/v3/sendToDevice/m.key.verification.accept/")
    /// Every `m.key.verification.cancel` sent to a device.
    static let cancel = RequestPattern(.put, pathPrefix: "/_matrix/client/v3/sendToDevice/m.key.verification.cancel/")

    /// Bob's laptop sends a request-less start and the user accepts it while the runtime's query of Bob's list is still
    /// unanswered: nothing goes to Bob until the query is answered with the laptop's keys; then one
    /// `m.key.verification.accept` for the start goes to the laptop, carrying a commitment, and no cancel is ever sent.
    @Test func anAcceptBeforeTheRuntimesQueryListsTheStartersKeysGoesOutWithTheAnswer() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time, epoch: PolicyLaunch.now)
        let unit = try await RuntimeUnit.make(time: time.timeSource, sender: server.sender(time: time.timeSource))
        let account = try await unit.signIn()
        let launch = try await PolicyLaunch.start(unit, account: account)
        let verification = await launch.owner.owner.assembly.services.verification
        let flow = try FlowID("legacy-start-1")
        try await launch.write { txn throws(StoreFailure) in
            try IdentityBindingStore.confirmGate(in: &txn)
            try verification.receive(toDevice: .start, sender: Self.bob, content: Self.legacyStart(flow), in: &txn)
        }

        // Act
        _ = try await launch.owner.submitter.submit(try Command(VerificationCommand.act(flow, .accept), lane: .independent, origin: .ui))
        let importer = await launch.owner.owner.importer
        _ = try await importer.importPending()
        let asked = await server.awaitRequest(Self.query)
        await time.settle()
        let sentBeforeTheAnswer = server.count(matching: Self.accept) + server.count(matching: Self.cancel)
        let answered = server.answer(Self.query, with: .ok(try Self.answer(listing: Self.bobLaptop, of: account.key)))
        await time.settle()
        let accepts = server.exchanges(matching: Self.accept)
        let cancels = server.count(matching: Self.cancel)
        await launch.quit()
        server.shutDown()

        // Assert
        #expect(Self.queriedUsers(asked).contains(Self.bob.rawValue))
        #expect(sentBeforeTheAnswer == 0)
        #expect(answered != nil)
        #expect(accepts.count == 1)
        #expect(accepts.map { Self.content($0)?.transaction } == [flow.rawValue])
        #expect(accepts.allSatisfy { !(Self.content($0)?.commitment ?? "").isEmpty })
        #expect(cancels == 0)
    }

    /// Bob's request-less SAS start `id` from his laptop, as nio sends one.
    static func legacyStart(_ id: FlowID) -> JSONValue {
        [
            "from_device": .string(bobLaptop.rawValue), "method": "m.sas.v1", "key_agreement_protocols": ["curve25519-hkdf-sha256"], "hashes": ["sha256"],
            "message_authentication_codes": ["hkdf-hmac-sha256.v2"], "short_authentication_string": ["decimal", "emoji"],
            "transaction_id": .string(id.rawValue),
        ]
    }

    /// A `/keys/query` answer listing `device` of Bob with keys of its own, signed by it; `account` only names the
    /// signing device's store, which signing never reads.
    static func answer(listing device: DeviceId, of account: AccountKey) throws -> JSONValue {
        let keys = try KeySigning.deviceKeys(of: try OlmAccountSecrets.generate(), for: OwnDevice(user: bob, device: device, account: account))
        let devices = JSONObject(members: [JSONObject.Member(key: JSONKey(device.rawValue), value: keys)])
        return ["device_keys": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(bob.rawValue), value: .object(devices))]))]
    }

    /// The users a `/keys/query` asked for.
    static func queriedUsers(_ wait: RequestWait) -> [String] {
        guard case .arrived(let exchange) = wait, case .parsed(let document) = exchange.request.body.json,
            let users = try? document.root["device_keys"]?.members()
        else {
            return []
        }
        return users.map(\.key.rawValue)
    }

    /// The transaction ID and commitment of the content a to-device send carries for Bob's laptop.
    static func content(_ exchange: ServerExchange) -> (transaction: String, commitment: String)? {
        guard case .parsed(let document) = exchange.request.body.json,
            let content = document.root["messages"]?[JSONKey(bob.rawValue)]?[JSONKey(bobLaptop.rawValue)],
            let transaction = try? content.decode(String.self, at: "transaction_id"), let commitment = try? content.decode(String.self, at: "commitment")
        else {
            return nil
        }
        return (transaction, commitment)
    }
}
