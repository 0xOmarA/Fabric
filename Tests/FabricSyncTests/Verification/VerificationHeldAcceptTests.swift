import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// Accepting a request-less start before this device listed the starting device's keys (EI 1.24, C70): the keys being
/// verified are the ones `/keys/query` lists, and the start itself asks for Bob's list, so the user's Accept can come
/// before that answer. The accept is held until the answer is recorded, then goes out, or fails the flow as an unknown
/// device when the answer does not list the device; an Accept after the answer goes out or fails at once. Through EI's
/// service over one store, the answers recorded by `e2ee.queryKeys`'s own recording step, which tells the service which
/// users each answer covered. Weaker oracle: Bob's events and the server's answers are written from the spec, and what
/// Fabric sends is read from its queued intents.
@Suite(.scratchDirectory)
struct VerificationHeldAcceptTests {
    /// The user accepts Bob's start while Bob's list is still to be queried: nothing is sent and the flow holds the
    /// accept; once the query's answer listing Bob's device is recorded, one `m.key.verification.accept` for the start
    /// goes to that device, with the key agreement, hash, MAC and short strings Fabric picks from Bob's offer and a
    /// commitment, and the flow waits for Bob's key.
    @Test func anAcceptBeforeTheStartersKeysAreListedIsHeldAndSentOnceTheQueryListsThem() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        try await bench.receive(.start, VerificationBench.legacyStart("t1"))
        let flow = try FlowID("t1")

        // Act
        let accepted = try await bench.write { service, txn throws(StoreFailure) in try service.perform(.accept, on: flow, in: &txn) }
        let held = try await bench.phase("t1")
        let sentWhileHeld = try await bench.toDeviceSends()
        try await Self.recordAnswer(on: bench, listing: [VerificationBench.bobDevice])
        let answered = try await bench.phase("t1")
        let sent = try await bench.toDeviceSends()

        // Assert
        #expect(accepted == .applied)
        #expect(Self.isHeld(held))
        #expect(sentWhileHeld.isEmpty)
        #expect(Self.isAcceptSent(answered))
        #expect(sent.map(\.type) == ["m.key.verification.accept"])
        #expect(sent.map(\.device) == [VerificationBench.bobDevice])
        #expect(sent.map(\.transaction) == ["t1"])
        #expect(sent.map { $0.text("key_agreement_protocol") } == ["curve25519-hkdf-sha256"])
        #expect(sent.map { $0.text("hash") } == ["sha256"])
        #expect(sent.map { $0.text("message_authentication_code") } == ["hkdf-hmac-sha256.v2"])
        #expect(sent.map { $0.texts("short_authentication_string") } == [["decimal", "emoji"]])
        #expect(sent.allSatisfy { !($0.text("commitment") ?? "").isEmpty })
    }

    /// A held accept whose answer lists another of Bob's devices but not the one that started: the flow fails as an
    /// unknown device and one `m.key.verification.cancel` with `m.key_mismatch` goes to the starting device.
    @Test func aHeldAcceptFailsWhenTheAnswerDoesNotListTheStartingDevice() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        try await bench.receive(.start, VerificationBench.legacyStart("t1"))
        let flow = try FlowID("t1")
        try await bench.write { service, txn throws(StoreFailure) in try service.perform(.accept, on: flow, in: &txn) }

        // Act
        try await Self.recordAnswer(on: bench, listing: [VerificationBench.bobPhone])
        let phase = try await bench.phase("t1")
        let sent = try await bench.toDeviceSends()

        // Assert
        #expect(phase == .done(.failed(.peerDeviceUnknown)))
        #expect(sent.map(\.type) == ["m.key.verification.cancel"])
        #expect(sent.map(\.code) == ["m.key_mismatch"])
        #expect(sent.map(\.device) == [VerificationBench.bobDevice])
        #expect(sent.map(\.transaction) == ["t1"])
    }

    /// Bob's list changes again while the query of the held accept is in flight, and that query's answer does not list
    /// the starting device: the list stays due for the next query, so the accept stays held and nothing is sent; the
    /// next answer lists the device and the accept goes out.
    @Test func aHeldAcceptWaitsForTheNextAnswerWhenTheListChangedWhileTheQueryWasInFlight() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        try await bench.receive(.start, VerificationBench.legacyStart("t1"))
        let flow = try FlowID("t1")
        try await bench.write { service, txn throws(StoreFailure) in try service.perform(.accept, on: flow, in: &txn) }
        let inFlight = try await bench.write { _, txn throws(StoreFailure) in
            try TrackedUserStore.pendingQueries(limit: QueryKeysKind.batchLimit, in: txn)
        }
        try await bench.write { _, txn throws(StoreFailure) in
            _ = try TrackedUserStore.markDirty(VerificationBench.bob, nid: try txn.intern(VerificationBench.bob), in: &txn)
        }

        // Act
        try await Self.recordAnswer(on: bench, listing: [], to: inFlight)
        let afterTheOvertakenAnswer = try await bench.phase("t1")
        let sentAfterTheOvertakenAnswer = try await bench.toDeviceSends()
        try await Self.recordAnswer(on: bench, listing: [VerificationBench.bobDevice])
        let afterTheNextAnswer = try await bench.phase("t1")
        let sent = try await bench.toDeviceSends()

        // Assert
        #expect(inFlight.map(\.user) == [VerificationBench.bob])
        #expect(Self.isHeld(afterTheOvertakenAnswer))
        #expect(sentAfterTheOvertakenAnswer.isEmpty)
        #expect(Self.isAcceptSent(afterTheNextAnswer))
        #expect(sent.map(\.type) == ["m.key.verification.accept"])
        #expect(sent.map(\.device) == [VerificationBench.bobDevice])
    }

    /// Bob's laptop is listed before it starts, as a member of a room this account shares is: its start marks Bob's list
    /// due for a query again, yet the keys it needs are stored, so the user's accept goes out at once.
    @Test func anAcceptOfAStartFromAListedDeviceGoesOutAtOnceThoughTheStartAskedForItsListAgain() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        try await bench.write { _, txn throws(StoreFailure) in
            _ = try TrackedUserStore.track(VerificationBench.bob, nid: try txn.intern(VerificationBench.bob), in: &txn)
        }
        try await Self.recordAnswer(on: bench, listing: [VerificationBench.bobDevice])
        try await bench.receive(.start, VerificationBench.legacyStart("t1"))
        let due = try await bench.write { _, txn throws(StoreFailure) in
            try TrackedUserStore.pendingQueries(limit: QueryKeysKind.batchLimit, in: txn)
        }
        let flow = try FlowID("t1")

        // Act
        let accepted = try await bench.write { service, txn throws(StoreFailure) in try service.perform(.accept, on: flow, in: &txn) }
        let phase = try await bench.phase("t1")
        let sent = try await bench.toDeviceSends()

        // Assert
        #expect(due.map(\.user) == [VerificationBench.bob])
        #expect(accepted == .applied)
        #expect(Self.isAcceptSent(phase))
        #expect(sent.map(\.type) == ["m.key.verification.accept"])
        #expect(sent.map(\.device) == [VerificationBench.bobDevice])
        #expect(sent.map(\.transaction) == ["t1"])
    }

    /// Bob's list is answered without the starting device before the user accepts: there is nothing to wait for, so the
    /// accept fails the flow at once as an unknown device and tells the starting device `m.key_mismatch`.
    @Test func anAcceptAfterAnAnswerWithoutTheStartingDeviceFailsAtOnce() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        try await bench.receive(.start, VerificationBench.legacyStart("t1"))
        try await Self.recordAnswer(on: bench, listing: [VerificationBench.bobPhone])
        let flow = try FlowID("t1")

        // Act
        try await bench.write { service, txn throws(StoreFailure) in try service.perform(.accept, on: flow, in: &txn) }
        let phase = try await bench.phase("t1")
        let sent = try await bench.toDeviceSends()

        // Assert
        #expect(phase == .done(.failed(.peerDeviceUnknown)))
        #expect(sent.map(\.type) == ["m.key.verification.cancel"])
        #expect(sent.map(\.code) == ["m.key_mismatch"])
        #expect(sent.map(\.device) == [VerificationBench.bobDevice])
    }

    /// Records a `/keys/query` answer listing `devices` of Bob, each with keys of its own signed by it, through
    /// `e2ee.queryKeys`'s recording step for `batch` (the users whose lists are due now unless given), with the bench's
    /// service as the kind's `DeviceListAnswers`, as the account's composition registers it.
    private static func recordAnswer(on bench: VerificationBench, listing devices: [DeviceId], to batch: [PendingQuery]? = nil) async throws {
        var listed: [JSONObject.Member] = []
        for device in devices {
            let owner = OwnDevice(user: VerificationBench.bob, device: device, account: bench.own.account)
            listed.append(JSONObject.Member(key: JSONKey(device.rawValue), value: try KeySigning.deviceKeys(of: try OlmAccountSecrets.generate(), for: owner)))
        }
        let body: JSONValue = [
            "device_keys": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(VerificationBench.bob.rawValue), value: .object(JSONObject(members: listed)))]))
        ]
        let result = try DeviceKeysQueryResult(json: try JSONDocument.parse(body.encoded()).root)
        let kind = QueryKeysKind(device: bench.own, sender: bench.harness.server, changes: .serverChanges, answers: bench.service)
        try await bench.write { _, txn throws(StoreFailure) in
            let covered: [PendingQuery]
            if let batch {
                covered = batch
            } else {
                covered = try TrackedUserStore.pendingQueries(limit: QueryKeysKind.batchLimit, in: txn)
            }
            _ = try kind.record(.query, .devices(result, .never), QueryKeysPayload(phase: .querying(covered)), in: &txn)
        }
    }

    /// Whether `phase` holds an accepted start for Bob's device.
    private static func isHeld(_ phase: VerificationPhase?) -> Bool {
        guard case .sasNegotiating(.acceptHeld(let start))? = phase else {
            return false
        }
        return start.fromDevice == VerificationBench.bobDevice
    }

    /// Whether `phase` sent this device's accept and waits for the starter's key.
    private static func isAcceptSent(_ phase: VerificationPhase?) -> Bool {
        guard case .sasNegotiating(.acceptSent(let agreement))? = phase, case .accepter = agreement.side else {
            return false
        }
        return true
    }
}

/// The members of a queued accept.
extension ToDeviceSend {
    /// The string member `name` of the content.
    fileprivate func text(_ name: String) -> String? {
        guard case .object(let object) = content, case .string(let text)? = object[JSONKey(name)] else {
            return nil
        }
        return text
    }

    /// The strings of the array member `name` of the content.
    fileprivate func texts(_ name: String) -> [String] {
        guard case .object(let object) = content, case .array(let items)? = object[JSONKey(name)] else {
            return []
        }
        return items.compactMap { item in
            guard case .string(let text) = item else {
                return nil
            }
            return text
        }
    }
}
