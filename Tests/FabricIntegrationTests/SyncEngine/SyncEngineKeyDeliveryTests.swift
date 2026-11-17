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
    @Test
    func lateKeyReordersAndHighlightsWithoutAnotherMessage() async throws {
        try await EngineFixture.with { fixture in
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
    /// vodozemac alone), on a lowered inline budget: Bob sends 16 messages in 4 Megolm sessions of 4, whose keys nio
    /// shares with Alice's second device (a nio peer cross-signed by Alice's identity, which also signs her Fabric device,
    /// whose master key the Fabric device records as verified, as a verification leaves it)
    /// but not with her Fabric device.
    /// Fabric stores the 16 events undecryptable and asks its cross-signed own device for each session; nio answers
    /// with 4 `m.forwarded_room_key` events, which arrive in one response and are imported in one head unit: exactly
    /// the inline budget's 8 of the 16 waiting events they unlock decrypt in that transaction, the 4 notification
    /// candidates among them first, every session with events left over becomes `redecrypt_mark` work, and
    /// `e2ee.redecrypt` drains the other 8 events in two chunks of 4. Each request went out before its key arrived, so
    /// each now owes its cancellation (`cancelling`), which `e2ee.cancelKeyRequests` sends at its pace; no job runs here.
    /// The budget and the chunk are lowered from the production 200 and 100 (`DecryptionBudget`, `RedecryptLimits`), so
    /// 16 events cross them as 400 do in production.
    @Test
    func sixteenEventsUnlockedByOneResponseDecryptEightInlineAndTheRestInChunksOfFour() async throws {
        try await EngineFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            let bob = try await fixture.keyPeer("bob")
            let second = try await fixture.keyPeer(account: try await fixture.aliceSecondDevice())
            let alice = fixture.alice
            let device = fixture.net.alice.deviceID
            let relevance = MarkedRelevance()
            let owner = try await fixture.acquire(relevance: relevance, membership: VisibleMembershipAtEvent(), inline: DecryptionBudget(inlineEvents: 8))
            try await owner.recordDeviceSinceEpoch()
            try await owner.publishDeviceKeys()
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            try await second.syncOnce()
            try await second.crossSignOwnDevice()
            try await second.crossSign(device)
            try await second.verify(device, of: alice)
            try await bob.syncOnce()
            let secondDevice = second.account.deviceID
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) == 1 }
            try await owner.settleIntents(prefix: "e2ee.queryKeys")
            try await ForwardedKeyScenario.learnCrossSigned(secondDevice, of: alice, owner: owner)
            try await ForwardedKeyScenario.learnCrossSigned(device, of: alice, owner: owner)
            try await ForwardedKeyScenario.verifyMasterHere(of: alice, owner: owner)
            let sent = try await ForwardedKeyScenario.sendWithheld(
                16, perSession: 4, from: bob, to: room, owner: owner, relevance: relevance, withholdingFrom: device, of: alice)
            let events = sent.map(\.event)
            let candidates = events.enumerated().filter { ForwardedKeyScenario.isCandidate($0.offset) }.map(\.element)
            try await second.syncOnce()
            try await owner.settleIntents(prefix: "e2ee.requestKey", observation: .windowOf(RequestKeyKind.arrivalWait)) { snapshot throws(StoreFailure) in
                let states = try EngineProbes.keyRequestStates(snapshot)
                return states.count == 4 && states.allSatisfy { $0 == 2 }
            }
            let answered = try await second.answerKeyRequests(expecting: 4)

            // Act
            try await owner.syncOnce { snapshot throws(StoreFailure) in
                let states = try EngineProbes.keyRequestStates(snapshot)
                return !states.isEmpty && states.allSatisfy { $0 == 5 }
            }
            let inline = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.decrypted(events, snapshot) }
            let marked = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.redecryptMarks(snapshot) }
            let chunks = try await ForwardedKeyScenario.drainRedecryption(owner, limits: RedecryptLimits(eventsPerChunk: 4, sessionsPerChunk: 4))
            let all = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.decrypted(events, snapshot) }
            await bob.stop()
            await second.stop()

            // Assert
            let deferred = Set(sent.filter { !inline.contains($0.event) }.map(\.session))
            #expect(answered == 4)
            #expect(Set(sent.map(\.session)).count == 4)
            #expect(inline.count == 8)
            #expect(Set(candidates).isSubset(of: Set(inline)))
            #expect(!deferred.isEmpty)
            #expect(marked == Int64(deferred.count))
            #expect(chunks == [4, 4])
            #expect(all.count == 16)
            await owner.release()
        }
    }

    /// Attack R2-PERFORMANCE-10 at the sync level (DC 6.4, 18.3; the reader-level variant is W0.2's): the response
    /// that carries a push rule muting one room, the room key of Bob's new Megolm session and the rooms' new messages
    /// reaches Fabric with `rooms` before `to_device` and `account_data` (the proxy serves tuwunel's own body, its
    /// members reordered). The head applies first: the encrypted message decrypts while its room is applied, so no
    /// key request is ever opened, and the muted room's message is counted under the new rule, exactly zero
    /// notifications with no recount pending, while an unmuted room's message counts one.
    @Test
    func roomsBeforeHeadBodyAppliesHeadFirst() async throws {
        try await EngineFixture.with { fixture in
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

