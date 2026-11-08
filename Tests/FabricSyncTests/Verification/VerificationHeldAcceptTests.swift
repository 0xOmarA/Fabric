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

/// Fixing the keys of a device this device has not listed yet (EI 1.24, C70): the keys being verified are the ones
/// `/keys/query` lists, and Bob's request or request-less start itself asks for his list, so the user's Accept of a
/// request-less start, Bob's start in a ready flow, or the user's own SAS start can come before that answer, as can an
/// accept after a known contact's new device started and so made his answered list due again, or the user's start after a
/// contact's new device took the user's in-room request, whose ready makes her answered list due again. The accept or start is
/// held until the answer is recorded, then goes out, or fails the flow as an unknown device when the answer does not list
/// the device or the user's server cannot answer; after the answer they go out or fail at once. Through EI's service over
/// one store, the answers recorded by `e2ee.queryKeys`'s own recording step, which tells the service which users each
/// answer covered. Weaker oracle: Bob's events and the server's answers are written from the spec, and what Fabric sends is read from its queued
/// intents; each accept's commitment is checked against the key Fabric sends next and Bob's start as he sent it.
@Suite(.scratchDirectory)
struct VerificationHeldAcceptTests {
    /// The user accepts Bob's start while Bob's list is still to be queried: nothing is sent and the flow holds the
    /// accept; once the query's answer listing Bob's device is recorded, one `m.key.verification.accept` for the start
    /// goes to that device, with the key agreement, hash, MAC and short strings Fabric picks from Bob's offer, and the
    /// flow waits for Bob's key. Bob's key is answered with Fabric's, the accept's commitment is the hash of that key and
    /// Bob's start as he sent it, and both sides' codes can be compared.
    @Test func anAcceptBeforeTheStartersKeysAreListedIsHeldAndSentOnceTheQueryListsThem() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        let start = VerificationBench.legacyStart("t1")
        try await bench.receive(.start, start)
        let flow = try FlowID("t1")

        // Act
        let accepted = try await bench.write { service, txn throws(StoreFailure) in try service.perform(.accept, on: flow, in: &txn) }
        let held = try await bench.phase("t1")
        let sentWhileHeld = try await bench.toDeviceSends()
        try await Self.recordAnswer(on: bench, listing: [VerificationBench.bobDevice])
        let answered = try await bench.phase("t1")
        let accepts = try await bench.toDeviceSends()
        let fabricKey = try await Self.exchangeKeys(on: bench, flow: "t1")
        let comparing = try await bench.phase("t1")
        let sent = try await bench.toDeviceSends()

        // Assert
        #expect(accepted == .applied)
        #expect(Self.isHeld(held))
        #expect(sentWhileHeld.isEmpty)
        #expect(Self.isAcceptSent(answered))
        #expect(accepts.map(\.type) == ["m.key.verification.accept"])
        #expect(accepts.map(\.device) == [VerificationBench.bobDevice])
        #expect(accepts.map(\.transaction) == ["t1"])
        #expect(accepts.map { $0.text("key_agreement_protocol") } == ["curve25519-hkdf-sha256"])
        #expect(accepts.map { $0.text("hash") } == ["sha256"])
        #expect(accepts.map { $0.text("message_authentication_code") } == ["hkdf-hmac-sha256.v2"])
        #expect(accepts.map { $0.texts("short_authentication_string") } == [["decimal", "emoji"]])
        #expect(sent.map(\.type) == ["m.key.verification.accept", "m.key.verification.key"])
        #expect(try Self.commits(accepts.first, to: fabricKey, over: start))
        #expect(Self.isComparing(comparing))
    }

    /// Bob's laptop asks by to-device request, the user accepts (the ready goes out) and the laptop starts SAS before
    /// this device's query of Bob's list is answered: the start is held and only the ready has gone out; once the answer
    /// listing the laptop is recorded, one accept for the start goes to it, and its commitment is the hash of the key
    /// Fabric sends after Bob's and Bob's start as he sent it.
    @Test func aStartInAReadyFlowBeforeTheRequestersKeysAreListedIsAcceptedOnceTheQueryListsThem() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        try await bench.receive(.request, VerificationBench.request("t1"))
        let flow = try FlowID("t1")
        try await bench.write { service, txn throws(StoreFailure) in try service.perform(.accept, on: flow, in: &txn) }
        let start = VerificationBench.legacyStart("t1")

        // Act
        try await bench.receive(.start, start)
        let held = try await bench.phase("t1")
        let sentWhileHeld = try await bench.toDeviceSends()
        try await Self.recordAnswer(on: bench, listing: [VerificationBench.bobDevice])
        let answered = try await bench.phase("t1")
        let fabricKey = try await Self.exchangeKeys(on: bench, flow: "t1")
        let comparing = try await bench.phase("t1")
        let sent = try await bench.toDeviceSends()

        // Assert
        #expect(Self.isHeld(held))
        #expect(sentWhileHeld.map(\.type) == ["m.key.verification.ready"])
        #expect(Self.isAcceptSent(answered))
        #expect(sent.map(\.type) == ["m.key.verification.ready", "m.key.verification.accept", "m.key.verification.key"])
        #expect(sent.map(\.device) == Array(repeating: VerificationBench.bobDevice, count: 3))
        #expect(sent.map(\.transaction) == ["t1", "t1", "t1"])
        #expect(try Self.commits(sent.first { $0.type == "m.key.verification.accept" }, to: fabricKey, over: start))
        #expect(Self.isComparing(comparing))
    }

    /// The user accepts Bob's request and starts SAS before Bob's list is answered: the start is held and only the ready
    /// has gone out; an answer overtaken by another change of Bob's list leaves it held; the next answer, listing the
    /// laptop, sends this device's `m.key.verification.start` to it with Fabric's offer, and the flow waits for the
    /// accept.
    @Test func aSasStartBeforeThePeersKeysAreListedIsHeldAndSentOnceTheQueryListsThem() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        try await bench.receive(.request, VerificationBench.request("t1"))
        let flow = try FlowID("t1")
        try await bench.write { service, txn throws(StoreFailure) in try service.perform(.accept, on: flow, in: &txn) }

        // Act
        let started = try await bench.write { service, txn throws(StoreFailure) in try service.perform(.startSas, on: flow, in: &txn) }
        let held = try await bench.phase("t1")
        let inFlight = try await bench.write { _, txn throws(StoreFailure) in
            try TrackedUserStore.pendingQueries(limit: QueryKeysKind.batchLimit, in: txn)
        }
        try await bench.write { _, txn throws(StoreFailure) in
            _ = try TrackedUserStore.markDirty(VerificationBench.bob, nid: try txn.intern(VerificationBench.bob), in: &txn)
        }
        try await Self.recordAnswer(on: bench, listing: [], to: inFlight)
        let afterTheOvertakenAnswer = try await bench.phase("t1")
        let sentWhileHeld = try await bench.toDeviceSends()
        try await Self.recordAnswer(on: bench, listing: [VerificationBench.bobDevice])
        let answered = try await bench.phase("t1")
        let sent = try await bench.toDeviceSends()

        // Assert
        #expect(started == .applied)
        #expect(held == .sasNegotiating(.startHeld))
        #expect(inFlight.map(\.user) == [VerificationBench.bob])
        #expect(afterTheOvertakenAnswer == .sasNegotiating(.startHeld))
        #expect(sentWhileHeld.map(\.type) == ["m.key.verification.ready"])
        #expect(Self.isStartSent(answered))
        #expect(sent.map(\.type) == ["m.key.verification.ready", "m.key.verification.start"])
        #expect(sent.map(\.device) == [VerificationBench.bobDevice, VerificationBench.bobDevice])
        #expect(sent.last?.text("method") == "m.sas.v1")
        #expect(sent.last?.text("from_device") == "SENDDEVICE")
        #expect(sent.last?.texts("key_agreement_protocols") == ["curve25519-hkdf-sha256", "curve25519"])
        #expect(sent.last?.texts("message_authentication_codes") == ["hkdf-hmac-sha256.v2", "hkdf-hmac-sha256"])
    }

    /// The user's SAS start is held for Bob's list and Bob's laptop starts too: Fabric never sent its start, so Bob's is
    /// the flow's start, held for the same answer; once the answer lists the laptop, one accept for Bob's start goes to
    /// it, committing to the key Fabric sends after Bob's and Bob's start, and no start of Fabric's ever goes out.
    @Test func thePeersStartWhileTheUsersStartIsHeldIsAcceptedOnceTheQueryListsTheDevice() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        try await bench.receive(.request, VerificationBench.request("t1"))
        let flow = try FlowID("t1")
        try await bench.write { service, txn throws(StoreFailure) in try service.perform(.accept, on: flow, in: &txn) }
        try await bench.write { service, txn throws(StoreFailure) in try service.perform(.startSas, on: flow, in: &txn) }
        let start = VerificationBench.legacyStart("t1")

        // Act
        try await bench.receive(.start, start)
        let held = try await bench.phase("t1")
        try await Self.recordAnswer(on: bench, listing: [VerificationBench.bobDevice])
        let answered = try await bench.phase("t1")
        let fabricKey = try await Self.exchangeKeys(on: bench, flow: "t1")
        let sent = try await bench.toDeviceSends()

        // Assert
        #expect(Self.isHeld(held))
        #expect(Self.isAcceptSent(answered))
        #expect(sent.map(\.type) == ["m.key.verification.ready", "m.key.verification.accept", "m.key.verification.key"])
        #expect(try Self.commits(sent.first { $0.type == "m.key.verification.accept" }, to: fabricKey, over: start))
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
        try await bench.track([VerificationBench.bob])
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

    /// Bob is a contact whose list was answered with his phone, and he starts from his new laptop: the start marks his
    /// list dirty, a change the next query answers, and the user accepts before that answer. The accept is held and
    /// nothing is sent; once the answer listing the laptop is recorded, one accept goes to the laptop, committing to the
    /// key Fabric sends after Bob's and Bob's start as he sent it.
    @Test func anAcceptOfANewDevicesStartWaitsForTheQueryItsChangedListIsDueFor() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        try await bench.track([VerificationBench.bob])
        try await Self.recordAnswer(on: bench, listing: [VerificationBench.bobPhone])
        let answeredBefore = try await bench.listState(of: VerificationBench.bob)
        let start = VerificationBench.legacyStart("t1")
        try await bench.receive(.start, start)
        let flow = try FlowID("t1")

        // Act
        let changed = try await bench.listState(of: VerificationBench.bob)
        try await bench.write { service, txn throws(StoreFailure) in try service.perform(.accept, on: flow, in: &txn) }
        let held = try await bench.phase("t1")
        let sentWhileHeld = try await bench.toDeviceSends()
        try await Self.recordAnswer(on: bench, listing: [VerificationBench.bobPhone, VerificationBench.bobDevice])
        let answered = try await bench.phase("t1")
        let fabricKey = try await Self.exchangeKeys(on: bench, flow: "t1")
        let sent = try await bench.toDeviceSends()

        // Assert
        guard case .fresh? = answeredBefore else {
            Issue.record("Bob's list must be answered before his laptop starts, not \(String(describing: answeredBefore))")
            return
        }
        #expect(changed == .dirty)
        #expect(Self.isHeld(held))
        #expect(sentWhileHeld.isEmpty)
        #expect(Self.isAcceptSent(answered))
        #expect(sent.map(\.type) == ["m.key.verification.accept", "m.key.verification.key"])
        #expect(sent.map(\.device) == [VerificationBench.bobDevice, VerificationBench.bobDevice])
        #expect(try Self.commits(sent.first, to: fabricKey, over: start))
    }

    /// The user accepts Bob's start while his list is due, and the query's answer names Bob's server among its
    /// `failures`: his list is now `failing` and no query of it is due, so nothing will list the starting device. The
    /// held accept fails at once as an unknown device, telling the starting device `m.key_mismatch`, instead of waiting
    /// for the flow's deadline.
    @Test func aHeldAcceptFailsAtOnceWhenTheStartersServerCannotAnswer() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        try await bench.receive(.start, VerificationBench.legacyStart("t1"))
        let flow = try FlowID("t1")
        try await bench.write { service, txn throws(StoreFailure) in try service.perform(.accept, on: flow, in: &txn) }
        let held = try await bench.phase("t1")

        // Act
        try await bench.recordQueryAnswer(["failures": ["example.org": ["errcode": "M_UNKNOWN", "error": "unreachable"]]])
        let list = try await bench.listState(of: VerificationBench.bob)
        let phase = try await bench.phase("t1")
        let sent = try await bench.toDeviceSends()

        // Assert
        #expect(Self.isHeld(held))
        #expect(list == .failing(consecutiveFailures: 1))
        #expect(phase == .done(.failed(.peerDeviceUnknown)))
        #expect(sent.map(\.type) == ["m.key.verification.cancel"])
        #expect(sent.map(\.code) == ["m.key_mismatch"])
        #expect(sent.map(\.device) == [VerificationBench.bobDevice])
        #expect(sent.map(\.transaction) == ["t1"])
    }

    /// The user asks Alice in their direct chat while her list is answered with her phone only, and her new laptop takes
    /// the request. Its in-room ready marks her list due, as a request would, so the user's SAS start is held and nothing
    /// but the request goes into the room; once the answer listing the laptop is recorded, this device's
    /// `m.key.verification.start` goes into the room relating to the request, and the flow waits for the accept.
    @Test func anInRoomReadyFromAnUnlistedDeviceMakesTheUsersStartWaitForTheAnswerListingIt() async throws {
        // Arrange
        let bench = try await VerificationBench.make()
        let alice = VerificationBench.alice
        let phone = try DeviceId("ALICEPHONE")
        let laptop = try DeviceId("ALICELAPTOP")
        try await bench.track([alice])
        try await Self.recordAnswer(on: bench, of: alice, listing: [phone])
        let answeredBefore = try await bench.listState(of: alice)
        let queued = try await bench.write { service, txn throws(StoreFailure) in try service.start(.user(alice), in: &txn) }
        let request = try EventId("$own-request")
        try await bench.write { service, txn throws(StoreFailure) in
            try service.recordInRoomRequest(request, room: VerificationBench.room, to: alice, in: &txn)
        }
        let ready = try VerificationBench.roomEvent(
            "$laptop-ready", type: "m.key.verification.ready", from: alice, device: laptop.rawValue, relatingTo: request.rawValue,
            content: ["methods": ["m.sas.v1"]])
        let flow = FlowID(event: request)

        // Act
        try await bench.receive(inRoom: ready)
        let changed = try await bench.listState(of: alice)
        let started = try await bench.write { service, txn throws(StoreFailure) in try service.perform(.startSas, on: flow, in: &txn) }
        let held = try await bench.phase(request.rawValue)
        let sentWhileHeld = try await bench.roomSends()
        try await Self.recordAnswer(on: bench, of: alice, listing: [phone, laptop])
        let answered = try await bench.phase(request.rawValue)
        let sent = try await bench.roomSends()

        // Assert
        guard case .fresh? = answeredBefore else {
            Issue.record("Alice's list must be answered before her laptop takes the request, not \(String(describing: answeredBefore))")
            return
        }
        #expect(queued == .requestedInRoom)
        #expect(changed == .dirty)
        #expect(started == .applied)
        #expect(held == .sasNegotiating(.startHeld))
        #expect(sentWhileHeld.map(\.type) == ["m.room.message"])
        #expect(Self.isStartSent(answered))
        #expect(sent.map(\.type) == ["m.room.message", "m.key.verification.start"])
        #expect(sent.last?.relatesTo == request.rawValue)
        #expect(sent.last?.text("method") == "m.sas.v1")
        #expect(sent.last?.text("from_device") == "SENDDEVICE")
    }

    /// Records a `/keys/query` answer listing `devices` of `user` (Bob unless given), each with keys of its own signed by
    /// it, through the bench's `e2ee.queryKeys`, which tells the service, for `batch` (the users whose lists are due now
    /// unless given).
    private static func recordAnswer(
        on bench: VerificationBench, of user: UserId = VerificationBench.bob, listing devices: [DeviceId], to batch: [PendingQuery]? = nil
    ) async throws {
        var listed: [JSONObject.Member] = []
        for device in devices {
            let owner = OwnDevice(user: user, device: device, account: bench.own.account)
            listed.append(JSONObject.Member(key: JSONKey(device.rawValue), value: try KeySigning.deviceKeys(of: try OlmAccountSecrets.generate(), for: owner)))
        }
        let body: JSONValue = [
            "device_keys": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(user.rawValue), value: .object(JSONObject(members: listed)))]))
        ]
        try await bench.recordQueryAnswer(body, to: batch)
    }

    /// Bob's laptop sends its `m.key.verification.key` in flow `id`, a fresh ephemeral key; returns the key Fabric sends
    /// back, the last to-device key it queued.
    private static func exchangeKeys(on bench: VerificationBench, flow id: String) async throws -> String? {
        let bobKey = try Curve25519PrivateKey.generate().publicKey.base64
        try await bench.receive(.key, ["key": .string(bobKey), "transaction_id": .string(id)])
        return try await bench.toDeviceSends().last { $0.type == "m.key.verification.key" }?.text("key")
    }

    /// Whether `accept`'s commitment is the one Fabric's ephemeral `key` and Bob's start `content` produce, the start's
    /// canonical JSON exactly as Bob sent it (spec "SAS verification": the starter checks it against the accepter's key).
    private static func commits(_ accept: ToDeviceSend?, to key: String?, over content: JSONValue) throws -> Bool {
        guard let commitment = accept?.text("commitment"), let key else {
            return false
        }
        return Sas.commitmentMatches(commitment, publicKey: try Curve25519PublicKey(base64: key), canonicalStartContent: try CanonicalJSON.encode(content))
            == .equal
    }

    /// Whether `phase` shows the codes to compare.
    private static func isComparing(_ phase: VerificationPhase?) -> Bool {
        guard case .sasComparing? = phase else {
            return false
        }
        return true
    }

    /// Whether `phase` sent this device's start and waits for the accept.
    private static func isStartSent(_ phase: VerificationPhase?) -> Bool {
        guard case .sasNegotiating(.startSent)? = phase else {
            return false
        }
        return true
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

/// The members of a queued in-room event.
extension RoomSend {
    /// The string member `name` of the content.
    fileprivate func text(_ name: String) -> String? {
        guard case .object(let object) = content, case .string(let text)? = object[JSONKey(name)] else {
            return nil
        }
        return text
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
