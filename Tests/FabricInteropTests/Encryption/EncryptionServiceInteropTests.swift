import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Testing

/// The encryption service over a real store with scripted room facts (EI 1.17, 1.19; EI 4.1 level L2: every
/// ciphertext is opened by vodozemac from Fabric's own inbound copy).
@Suite(.scratchDirectory)
struct EncryptionServiceInteropTests {
    /// `encrypt` uses exactly the prepared session and never replaces or creates one: in a room whose limit is
    /// two messages, the first two encryptions use indices 0 and 1 of the prepared session, the second marks it
    /// retiring, and the third is refused with `sessionReplaced` while the row still holds the same session; in a
    /// room without a session, `encrypt` is refused and creates none. Only the next `prepareShares` brings a new
    /// session. vodozemac opens both ciphertexts to the committed payloads at the indices Fabric reported.
    @Test
    func encryptNeverRotates() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let room = try RoomId("!limit:fabric.test")
            let empty = try RoomId("!empty:fabric.test")
            let unit = try await EncryptionUnit.create(
                room: room, parameters: RoomEncryptionParameters(algorithm: .megolmV1, period: .specDefault, messages: .declared(2)))
            unit.facts.set(room: empty, encryption: .encrypted(.megolm, downgrade: .none), joined: [unit.user])
            let prepared = try await unit.preparedSession(room, send: IntentID.random())
            let contents = try ["first", "second", "third"].map { try OutgoingContent.text($0) }

            // Act
            var attempts: [EncryptAttempt] = []
            for content in contents {
                attempts.append(try await unit.encrypt(content, in: room, with: prepared))
            }
            let elsewhere = try await unit.encrypt(contents[0], in: empty, with: prepared)
            let stored = try await unit.storedSession(of: room)
            let storedElsewhere = try await unit.storedSession(of: empty)
            let next = try await unit.preparedSession(room, send: IntentID.random())

            // Assert
            guard case .encrypted(let first) = attempts[0], case .encrypted(let second) = attempts[1] else {
                Issue.record("the first two encryptions were refused: \(attempts)")
                return
            }
            #expect(attempts[2] == .sessionReplaced)
            #expect(elsewhere == .sessionReplaced)
            #expect([first.index, second.index] == [0, 1])
            #expect(first.session == prepared && second.session == prepared)
            #expect(stored == .session(id: prepared.sessionId.rawValue, retirement: .retiring, messages: 2))
            #expect(storedElsewhere == .none)
            #expect(next != prepared)
            let opening = try await MegolmOpening.importing(try await unit.exportedOwnCopy(of: prepared), into: oracle)
            let opened = [try await opening.open(first), try await opening.open(second)]
            #expect(opened == [OpenedPayload(payload: contents[0].payload(in: room), index: 0), OpenedPayload(payload: contents[1].payload(in: room), index: 1)])
        }
    }

    /// Every trigger of EI 1.19 sends a send prepared before it back to `prepareShares`: the message limit
    /// reached by another send, the period passed on the homeserver clock, a boot-session change, a member's
    /// leave, a non-join membership in a limited timeline, a recipient device deleted or newly excluded by the
    /// policy, and a history-visibility change across the shared-history boundary. Each fires with no other
    /// preparation in between, so a trigger only `prepareShares` noticed would let the held send through.
    /// Whatever the trigger, the held send's `encrypt` is refused, the row is left marked retiring, its next
    /// preparation returns another session, and vodozemac opens the retried ciphertext at index 0 of that
    /// session (attacks R1-IC-06, R2-INTEGRITY-12).
    @Test(arguments: RotationTriggerCase.allCases)
    func retiringMarkRefusesPreparedSessionWhateverTheTrigger(_ trigger: RotationTriggerCase) async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let room = try RoomId("!triggers:fabric.test")
            let bob = try UserId("@bob:fabric.test")
            let phone = try DeviceId("BOBPHONE")
            let unit = try await EncryptionUnit.create(room: room, members: [bob], parameters: trigger.parameters)
            try await unit.addDeviceWithSession(phone, of: bob)
            let held = IntentID.random()
            let prepared = try await unit.preparedSession(room, send: held)
            let sharedBefore = try await unit.shareStates(of: prepared)
            try await trigger.fire(on: unit, room: room, prepared: prepared, member: bob, device: phone)
            let content = try OutgoingContent.text("held between prepare and encrypt")

            // Act
            let refused = try await unit.encrypt(content, in: room, with: prepared)
            let markAfterRefusal = try await unit.storedSession(of: room)
            let reprepared = try await unit.preparedSession(room, send: held)
            let retried = try await unit.encrypt(content, in: room, with: reprepared)

            // Assert
            #expect(sharedBefore == ["BOBPHONE": 2])
            #expect(refused == .sessionReplaced)
            #expect(
                markAfterRefusal == .session(id: prepared.sessionId.rawValue, retirement: .retiring, messages: trigger.messagesBeforeHeld))
            #expect(reprepared != prepared)
            guard case .encrypted(let encrypted) = retried else {
                Issue.record("the re-prepared send was refused")
                return
            }
            #expect(encrypted.session == reprepared)
            let opening = try await MegolmOpening.importing(try await unit.exportedOwnCopy(of: reprepared), into: oracle)
            #expect(try await opening.open(encrypted) == OpenedPayload(payload: content.payload(in: room), index: 0))
        }
    }

    /// One decision for every content type (Law 18, C94 part): text, image, edit, reply, call invite, verification
    /// request, sticker and poll get the same decision in a room whose encryption is unknown (await the state), confirmed
    /// absent (plaintext), Megolm (encrypt) or an unknown algorithm (refuse), and a redaction and a reaction are
    /// server-readable in each (DC 9.4's named exceptions; the reaction since the owner's report R19). In the Megolm room
    /// every other type encrypts to `m.room.encrypted`, the relations of the edit and reply are copied to the cleartext,
    /// and vodozemac opens each to the exact payload.
    @Test
    func everyContentTypeUsesTheSameDecision() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let rooms = try RoomStateCase.allCases.map { StateRoom(state: $0, room: try RoomId("!\($0.rawValue):fabric.test")) }
            let megolmRoom = try RoomId("!decided:fabric.test")
            let unit = try await EncryptionUnit.create(room: megolmRoom)
            for entry in rooms {
                unit.facts.set(room: entry.room, encryption: entry.state.fact, joined: [unit.user])
            }
            let contents = try OutgoingContent.everyType()
            let redaction = try EventType("m.room.redaction")
            let reaction = try EventType("m.reaction")
            let service = unit.service
            let session = try await unit.preparedSession(megolmRoom, send: IntentID.random())

            // Act
            let decisions = try await unit.core.read { txn throws(StoreFailure) in
                try rooms.map { entry throws(StoreFailure) in
                    try (contents.map(\.eventType) + [redaction, reaction]).map { type throws(StoreFailure) in
                        try service.decide(room: entry.room, eventType: type, in: txn)
                    }
                }
            }
            var encrypted: [EncryptAttempt] = []
            for content in contents {
                encrypted.append(try await unit.encrypt(content, in: megolmRoom, with: session))
            }

            // Assert
            let typeCount = contents.count
            for (index, entry) in rooms.enumerated() {
                #expect(Array(decisions[index].prefix(typeCount)) == Array(repeating: entry.state.expected, count: typeCount))
                #expect(Array(decisions[index].suffix(2)) == [.serverReadable(redaction), .serverReadable(reaction)])
            }
            let opening = try await MegolmOpening.importing(try await unit.exportedOwnCopy(of: session), into: oracle)
            for (index, attempt) in encrypted.enumerated() {
                guard case .encrypted(let result) = attempt else {
                    Issue.record("content \(index) was refused")
                    continue
                }
                #expect(result.eventType.rawValue == "m.room.encrypted")
                #expect(result.content.relation == contents[index].content["m.relates_to"])
                #expect(try await opening.open(result) == OpenedPayload(payload: contents[index].payload(in: megolmRoom), index: Int64(index)))
            }
        }
    }

    /// After a relaunch the homeserver's time is unknown until a response carries a `Date`, so the period of a
    /// session prepared before cannot be checked: `encrypt` refuses the held send without marking the row,
    /// the next preparation waits for the time, and once the time is known the same session is prepared again
    /// and encrypts at index 0 (EI 1.19, E9).
    @Test
    func encryptWithoutHomeserverTimeRefusesWithoutRetiring() async throws {
        // Arrange
        let room = try RoomId("!clockless:fabric.test")
        let unit = try await EncryptionUnit.create(room: room)
        let held = IntentID.random()
        let prepared = try await unit.preparedSession(room, send: held)
        let content = try OutgoingContent.text("prepared before the relaunch")
        unit.clock.forget()

        // Act
        let refused = try await unit.encrypt(content, in: room, with: prepared)
        let stored = try await unit.storedSession(of: room)
        let waiting = try await unit.prepare(room, send: held)
        unit.clock.observe(.start)
        let reprepared = try await unit.preparedSession(room, send: held)
        let retried = try await unit.encrypt(content, in: room, with: reprepared)

        // Assert
        #expect(refused == .sessionReplaced)
        #expect(stored == .session(id: prepared.sessionId.rawValue, retirement: .active, messages: 0))
        guard case .waiting(.homeserverTimeUnknown, _) = waiting else {
            Issue.record("the preparation without time did not wait for it: \(waiting)")
            return
        }
        #expect(reprepared == prepared)
        guard case .encrypted(let encrypted) = retried else {
            Issue.record("the send was refused once the time was known")
            return
        }
        #expect(encrypted.session == prepared && encrypted.index == 0)
    }

    /// Carol's list has not arrived when the bounded wait ends: she becomes a deferred recipient entitled from
    /// index 0 and gets one `m.no_olm` notice to all her devices. Two messages later her list arrives with a
    /// device; the next preparation shares the session with that device from index 0, not from the session's
    /// current index, and vodozemac reads the shared key as starting at index 0 (EI 1.17).
    @Test
    func deferredRecipientIsSharedFromItsIndexWhenItsListArrives() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let room = try RoomId("!deferred:fabric.test")
            let carol = try UserId("@carol:fabric.test")
            let laptop = try DeviceId("CAROLLAPTOP")
            let unit = try await EncryptionUnit.create(room: room)
            unit.facts.update(room) { $0.recipients = .known(ShareRecipients(joined: [unit.user, carol], invited: [])) }
            let first = try await unit.prepare(room, send: IntentID.random())
            guard case .ready(let session, _, _) = first else {
                Issue.record("the first preparation was not ready: \(first)")
                return
            }
            for text in ["one", "two"] {
                _ = try await unit.encrypt(try .text(text), in: room, with: session)
            }
            try await unit.addDeviceWithSession(laptop, of: carol)
            try await unit.markListsFresh([carol])

            // Act
            let second = try await unit.prepare(room, send: IntentID.random())
            let payloads = try await unit.toDevicePayloads()

            // Assert
            guard case .ready(let sameSession, _, let outcome) = second else {
                Issue.record("the second preparation was not ready: \(second)")
                return
            }
            #expect(sameSession == session)
            #expect(Self.deferred(first, carol))
            #expect(outcome == .allDevices)
            #expect(try await unit.shareStates(of: session) == ["CAROLLAPTOP": 2])
            let notices = payloads.compactMap(\.message.plaintextTargets)
            #expect(notices == [[PlaintextTarget(user: carol, target: "*", code: "m.no_olm")]])
            let keys = payloads.compactMap(\.message.roomKey)
            #expect(keys.count == 1)
            let inbound = try await oracle.send("inbound_group_new", ["session_key": .string(keys.first ?? "")])
            #expect(try inbound.decode(Bool.self, at: "accepted"))
            #expect(try inbound.decode(Int.self, at: "first_known_index") == 0)
        }
    }

    /// Whether `preparation` is ready with exactly carol deferred.
    private static func deferred(_ preparation: SharePreparation, _ carol: UserId) -> Bool {
        guard case .ready(_, _, .withheldFrom(let devices)) = preparation else {
            return false
        }
        return devices == [WithheldDevice(user: carol, target: .allDevices, code: .noOlm)]
    }
}
