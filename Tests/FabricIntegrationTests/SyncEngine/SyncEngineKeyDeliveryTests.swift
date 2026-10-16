import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Keys that reach Alice's device through the stream (backbone 2.1, 2.3; DC 6.4, 10, 11, 18.1 C87, 18.3; EI 1.20,
/// 1.22; attacks R2-PERFORMANCE-10, R2-PERFORMANCE-11). The counterparts are nio peers over tuwunel: Bob's nio builds
/// every Megolm session and keeps a session's key from Alice's Fabric device when a test needs a late key, and a nio
/// peer logged in as Alice's second device forwards keys; vodozemac sits under nio, so every key, ciphertext and
/// forward comes from implementations Fabric shares no code with.
@Suite(.scratchDirectory)
struct SyncEngineKeyDeliveryTests {
    /// C87: Bob mentions Alice in an encrypted room, keeping the session's key from her Fabric device. The mention
    /// moves the room to the top of the list as it arrives (DC 10.4 bumps on the placed `m.room.encrypted`), with the
    /// "encrypted message" preview and no highlight. Bob then sends only the key, and the sync that delivers it
    /// decrypts the mention, highlights the room once with no undecryptable event left in its counts, and shows the
    /// mention's text, with no later message: the room list, summary and counts are projections recomputed in the
    /// key's transaction. (Only Alice's two rooms are compared: tuwunel also puts her in its server-notices room.)
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func lateKeyReordersAndHighlightsWithoutAnotherMessage() async throws {
        try await EngineFixture.with(suite: "w61-latekey") { fixture in
            // Arrange
            let bob = try await fixture.keyPeer("bob")
            let alice = fixture.alice
            let device = fixture.net.alice.deviceID
            let owner = try await fixture.acquire()
            try await owner.publishDeviceKeys()
            let encrypted = try await fixture.sharedRoom(with: bob, encrypted: true)
            let plain = try await fixture.sharedRoom(with: bob, encrypted: false)
            let news = try await bob.sendText("plain news", to: plain)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(news, in: plain, snapshot) }
            let rooms = [encrypted.rawValue, plain.rawValue]
            let orderBefore = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.listOrder(snapshot).filter(rooms.contains) }
            let held = try #require(
                try await bob.sendWithheld(["Alice, look at this"], mentions: [alice], to: encrypted, withholdingFrom: device, of: alice).first)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(held.event, in: encrypted, snapshot) }
            let waiting = try await owner.read { snapshot throws(StoreFailure) in try LateKeyView.of(encrypted, held.event, account: alice, snapshot) }

            // Act
            try await bob.releaseHeld([held.session], to: device, of: alice)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(held.event, snapshot) != nil }
            let decrypted = try await owner.read { snapshot throws(StoreFailure) in try LateKeyView.of(encrypted, held.event, account: alice, snapshot) }
            await bob.stop()

            // Assert
            #expect(orderBefore == [plain.rawValue, encrypted.rawValue])
            #expect(waiting.order.filter(rooms.contains) == [encrypted.rawValue, plain.rawValue])
            #expect(waiting.preview == .undecryptable)
            #expect(waiting.highlight?.value == 0)
            #expect(waiting.undecryptableCounted == 1)
            #expect(waiting.body == nil)
            #expect(decrypted.order.filter(rooms.contains) == [encrypted.rawValue, plain.rawValue])
            #expect(decrypted.preview == .text)
            #expect(decrypted.highlight?.value == 1)
            #expect(decrypted.undecryptableCounted == 0)
            #expect(decrypted.body == "Alice, look at this")
            #expect(decrypted.latest == held.event.rawValue)
            await owner.release()
        }
    }

    /// Attack R2-PERFORMANCE-11 through a real sync response (DC 18.3; W5.1's transaction-level variant runs on
    /// vodozemac alone): Bob sends 400 messages in 50 Megolm sessions of 8, whose keys nio shares with Alice's second
    /// device (a nio peer cross-signed by Alice's identity) but not with her Fabric device. Fabric stores the 400
    /// events undecryptable and asks its cross-signed own device for each session; nio answers with 50
    /// `m.forwarded_room_key` events, which arrive in one response and are imported in one head unit (a head unit
    /// holds at most 100 to-device events, `SegmentBudget`): exactly 200 of the 400 waiting events they unlock decrypt
    /// in that transaction, the 100 notification candidates among them first, every session with events left over
    /// becomes `redecrypt_mark` work, and `e2ee.redecrypt` drains the other 200 events in two chunks of 100.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(15)))
    func fourHundredEventsUnlockedByOneResponseDecryptAtMostTwoHundredInline() async throws {
        try await EngineFixture.with(suite: "w61-forwards") { fixture in
            // Arrange
            let bob = try await fixture.keyPeer("bob")
            let second = try await fixture.keyPeer(account: try await fixture.aliceSecondDevice())
            let alice = fixture.alice
            let device = fixture.net.alice.deviceID
            let relevance = MarkedRelevance()
            let owner = try await fixture.acquire(relevance: relevance, membership: VisibleMembershipAtEvent())
            try await owner.recordDeviceSinceEpoch()
            try await owner.publishDeviceKeys()
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            try await second.syncOnce()
            try await second.crossSignOwnDevice()
            try await second.verify(device, of: alice)
            try await bob.syncOnce()
            let secondDevice = second.account.deviceID
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) == 1 }
            try await owner.settleIntents(prefix: "e2ee.queryKeys")
            try await eventually("Fabric knows the cross-signed second device", timeout: .seconds(60)) {
                try await owner.syncOnce { _ throws(StoreFailure) in true }
                try await owner.settleIntents(prefix: "e2ee.queryKeys")
                return try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.crossSignedDeviceKnown(secondDevice, of: alice, snapshot) }
            }
            let sent = try await ForwardedKeyScenario.sendWithheld(
                400, from: bob, to: room, owner: owner, relevance: relevance, withholdingFrom: device, of: alice)
            let events = sent.map(\.event)
            let candidates = events.enumerated().filter { ForwardedKeyScenario.isCandidate($0.offset) }.map(\.element)
            try await second.syncOnce()
            try await owner.settleIntents(prefix: "e2ee.requestKey", timeout: .seconds(300))
            let answered = try await second.answerKeyRequests(expecting: 50, timeout: .seconds(180))

            // Act
            try await owner.syncOnce(timeout: .seconds(120)) { snapshot throws(StoreFailure) in
                try EngineProbes.keyRequestStates(snapshot).allSatisfy { $0 == 3 }
            }
            let inline = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.decrypted(events, snapshot) }
            let marked = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.redecryptMarks(snapshot) }
            let chunks = try await ForwardedKeyScenario.drainRedecryption(owner)
            let all = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.decrypted(events, snapshot) }
            await bob.stop()
            await second.stop()

            // Assert
            let deferred = Set(sent.filter { !inline.contains($0.event) }.map(\.session))
            #expect(answered == 50)
            #expect(Set(sent.map(\.session)).count == 50)
            #expect(inline.count == 200)
            #expect(Set(candidates).isSubset(of: Set(inline)))
            #expect(!deferred.isEmpty)
            #expect(marked == Int64(deferred.count))
            #expect(chunks == [100, 100])
            #expect(all.count == 400)
            await owner.release()
        }
    }

    /// Attack R2-PERFORMANCE-10 at the sync level (DC 6.4, 18.3; the reader-level variant is W0.2's): the response
    /// that carries a push rule muting one room, the room key of Bob's new Megolm session and the rooms' new messages
    /// reaches Fabric with `rooms` before `to_device` and `account_data` (the proxy serves tuwunel's own body, its
    /// members reordered). The head applies first: the encrypted message decrypts while its room is applied, so no
    /// key request is ever opened, and the muted room's message is counted under the new rule, exactly zero
    /// notifications with no recount pending, while an unmuted room's message counts one.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func roomsBeforeHeadBodyAppliesHeadFirst() async throws {
        try await EngineFixture.with(suite: "w61-headfirst") { fixture in
            // Arrange
            let bob = try await fixture.keyPeer("bob")
            let alice = fixture.alice
            let owner = try await fixture.acquire()
            try await owner.publishDeviceKeys()
            let encrypted = try await fixture.sharedRoom(with: bob, encrypted: true)
            let muted = try await fixture.sharedRoom(with: bob, encrypted: false)
            let loud = try await fixture.sharedRoom(with: bob, encrypted: false)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: loud, snapshot) == 1 }
            let since = try #require(try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) })
            try await fixture.muteRoom(muted)
            _ = try await bob.peer.send("ext_ei_rotate", ["room": .string(encrypted.rawValue)])
            let secret = try await bob.sendText("keyed in the same response", to: encrypted)
            try await bob.sendText("muted message", to: muted)
            try await bob.sendText("loud message", to: loud)
            let body = try HeadFirstBody(server: try await fixture.directSync(after: since))
            try await fixture.net.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present), .replace(ReplacementResponse(status: 200, body: .text(body.text)), forward: .never),
                times: 1)

            // Act
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) == body.nextBatch }
            let plaintext = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(secret, snapshot) }
            let requests = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.keyRequestStates(snapshot) }
            let mutedCount = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.notify(of: muted, account: alice, snapshot) }
            let loudCount = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.notify(of: loud, account: alice, snapshot) }
            await bob.stop()

            // Assert
            #expect(body.order.first == "rooms")
            #expect(body.order.contains("to_device"))
            #expect(body.order.contains("account_data"))
            #expect(body.carriesPushRules)
            #expect(body.toDeviceEvents >= 1)
            #expect(plaintext == "keyed in the same response")
            #expect(requests.isEmpty)
            #expect(mutedCount?.value == 0)
            #expect(loudCount?.value == 1)
            await owner.release()
        }
    }
}

/// What the late-key test reads about the encrypted room after each sync.
struct LateKeyView: Sendable {
    /// The room list.
    let order: [String]
    /// The room's preview state.
    let preview: PreviewState?
    /// The room's total highlight count.
    let highlight: UnreadCount?
    /// The mention's decrypted body.
    let body: String?
    /// The room's latest event.
    let latest: String?

    /// The undecryptable events the highlight count names as its uncertainty; zero when none is named.
    var undecryptableCounted: Int {
        guard case .atLeast(_, let uncertainty) = highlight else {
            return 0
        }
        return uncertainty.causes.reduce(0) { total, cause in
            guard case .undecryptable(let count) = cause else {
                return total
            }
            return total + count
        }
    }

    /// The view of `room`, whose mention is `event`.
    static func of(_ room: RoomId, _ event: EventId, account: UserId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> LateKeyView {
        LateKeyView(
            order: try EngineProbes.listOrder(snapshot), preview: try EngineProbes.previewState(of: room, snapshot),
            highlight: try EngineProbes.highlight(of: room, account: account, snapshot), body: try EngineProbes.decryptedBody(event, snapshot),
            latest: try EngineProbes.latestEvent(of: room, snapshot))
    }
}

