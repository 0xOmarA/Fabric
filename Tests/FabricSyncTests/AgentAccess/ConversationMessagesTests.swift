import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// The messages agent access reads (agent access 15.4, 4.10): `ConversationMessages` over a store whose rooms the
/// tests place events in. A window reads only its own room's rows, whatever event or cursor it is given; a page never
/// crosses a gap and names the gap it stopped at for a fill; `after` pages forward from the oldest, `around` opens an
/// event's context; membership changes read as the change they make; an encrypted reaction whose key is missing is no
/// message, nor is one taken back; a message from a device its owner has not cross-signed, or edited from one, carries no text while one from
/// a cross-signed device keeps it; a gap the server cannot fill is read past; a message the push rules highlight
/// mentions the user; the senders of the newest messages come newest first.
@Suite(.scratchDirectory)
struct ConversationMessagesTests {
    /// The other room of the confinement test.
    static let other = try! RoomId("!other:example.org")

    /// An event of another room, as `around` or as the cursor of one of its windows (the middle of its three messages),
    /// reads nothing of that room through this room's messages: the event is not placed here, and the cursor reads no
    /// rows before or after it (the breach: the focus was found by event alone, so another room's messages came back
    /// labelled as this room).
    @Test func aWindowNeverReadsAnotherRoom() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        try await harness.join(Self.other)
        try await Self.place(SendHarness.room, [UnreadEvent.message("$here", body: "here")], edges: try UnreadEdges.first(), in: harness)
        try await Self.place(
            Self.other, (1...3).map { UnreadEvent.message("$there-\($0)", body: "secret") }, edges: try UnreadEdges.first(), in: harness)
        let here = Self.messages(SendHarness.room, harness)
        let there = try #require(try await Self.messages(Self.other, harness).window(.latest, limit: 2, events: false))
        let cursor = try #require(there.olderCursor)

        // Act
        let around = try await here.window(.around(try EventId("$there-1")), limit: 10, events: false)
        let before = try await here.window(.before(cursor), limit: 10, events: false)
        let after = try await here.window(.after(cursor), limit: 10, events: false)
        let own = try await here.window(.around(try EventId("$here")), limit: 10, events: false)

        // Assert
        #expect(around == nil)
        #expect(before?.messages.map(\.id) == [])
        #expect(after?.messages.map(\.id) == [])
        #expect(own?.messages.map(\.id) == [try EventId("$here")])
    }

    /// After a limited sync the main sequence is m1, a gap, m2, m3: the latest three messages are m2 and m3 with
    /// `older: loading`, never m1 as if the three were contiguous; the page before m2 is empty, still loading, and
    /// keeps its place at m2; a page after m1 is empty with `newer: more` and keeps its place at m1. Each of the three
    /// names that one gap to be filled; a page that meets no gap names none.
    @Test func aPageStopsAtAGap() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        try await Self.place(SendHarness.room, [UnreadEvent.message("$m1")], edges: try UnreadEdges.first(), in: harness)
        try await Self.place(
            SendHarness.room, [UnreadEvent.message("$m2"), UnreadEvent.message("$m3")],
            edges: try UnreadEdges.next(since: 1, limit: 2, limited: .limited, prevBatch: 1), in: harness)
        let messages = Self.messages(SendHarness.room, harness)

        // Act
        let latest = try #require(try await messages.window(.latest, limit: 3, events: false))
        let gapSide = try #require(latest.olderCursor)
        let older = try #require(try await messages.window(.before(gapSide), limit: 3, events: false))
        let first = try #require(try await messages.window(.around(try EventId("$m1")), limit: 1, events: false))
        let beforeGap = try #require(first.newerCursor)
        let forward = try #require(try await messages.window(.after(beforeGap), limit: 3, events: false))

        // Assert
        #expect(latest.messages.map(\.id) == [try EventId("$m2"), try EventId("$m3")])
        #expect(latest.older == .loading)
        #expect(latest.newer == .latest)
        #expect(older.messages.isEmpty)
        #expect(older.older == .loading)
        #expect(older.olderCursor == latest.olderCursor)
        #expect(first.messages.map(\.id) == [try EventId("$m1")])
        #expect(forward.messages.isEmpty)
        #expect(forward.newer == .more)
        #expect(forward.newerCursor == first.newerCursor)
        #expect(latest.fillable.count == 1)
        #expect(older.fillable == latest.fillable)
        #expect(forward.fillable == latest.fillable)
        let unbroken = try #require(try await messages.window(.after(gapSide), limit: 3, events: false))
        #expect(unbroken.fillable.isEmpty)
    }

    /// Five messages: a page after the first holds the next two with `newer: more`, the page after it the last two with
    /// `newer: latest`, and nothing is lost or repeated; a page around the third holds the second to the fourth.
    @Test func afterPagesForwardAndAroundOpensTheContext() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let ids = try (1...5).map { try EventId("$m\($0)") }
        try await Self.place(SendHarness.room, ids.map { UnreadEvent.message($0.rawValue) }, edges: try UnreadEdges.first(), in: harness)
        let messages = Self.messages(SendHarness.room, harness)
        let start = try #require(try await messages.window(.around(ids[0]), limit: 1, events: false))
        let afterFirst = try #require(start.newerCursor)

        // Act
        let second = try #require(try await messages.window(.after(afterFirst), limit: 2, events: false))
        let afterThird = try #require(second.newerCursor)
        let third = try #require(try await messages.window(.after(afterThird), limit: 5, events: false))
        let around = try #require(try await messages.window(.around(ids[2]), limit: 3, events: false))

        // Assert
        #expect(second.messages.map(\.id) == Array(ids[1...2]))
        #expect(second.newer == .more)
        #expect(third.messages.map(\.id) == Array(ids[3...4]))
        #expect(third.newer == .latest)
        #expect(around.messages.map(\.id) == Array(ids[1...3]))
        #expect(around.older == .more)
        #expect(around.newer == .more)
    }

    /// With membership changes included, each member event reads as the change it makes against the content it
    /// replaced: a join after a join is a display name or avatar change, a leave after a ban an unban, a leave another
    /// member made a removal; a join after a join that changes nothing is not shown.
    @Test func memberEventsReadAsTheChangeTheyMake() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let ann = "@ann:example.org"
        let bob = UnreadFixture.bob
        let events = [
            Self.member("$joined", ann, by: try UserId(ann), #"{"membership":"join","displayname":"Ann"}"#, previous: nil),
            Self.member("$renamed", ann, by: try UserId(ann), #"{"membership":"join","displayname":"Annie"}"#, previous: #"{"membership":"join","displayname":"Ann"}"#),
            Self.member("$photo", ann, by: try UserId(ann), #"{"membership":"join","displayname":"Annie","avatar_url":"mxc:\/\/a\/b"}"#, previous: #"{"membership":"join","displayname":"Annie"}"#),
            Self.member("$same", ann, by: try UserId(ann), #"{"membership":"join","displayname":"Annie"}"#, previous: #"{"membership":"join","displayname":"Annie"}"#),
            Self.member("$removed", ann, by: bob, #"{"membership":"leave"}"#, previous: #"{"membership":"join","displayname":"Annie"}"#),
            Self.member("$banned", ann, by: bob, #"{"membership":"ban"}"#, previous: #"{"membership":"leave"}"#),
            Self.member("$unbanned", ann, by: bob, #"{"membership":"leave"}"#, previous: #"{"membership":"ban"}"#),
        ]
        try await Self.place(SendHarness.room, events, edges: try UnreadEdges.first(), in: harness)

        // Act
        let window = try #require(try await Self.messages(SendHarness.room, harness).window(.latest, limit: 20, events: true))

        // Assert
        #expect(window.messages.map(\.id.rawValue) == ["$joined", "$renamed", "$photo", "$removed", "$banned", "$unbanned"])
        #expect(
            window.messages.map(\.text) == [
                "\(ann) joined", "\(ann) changed their display name to Annie", "\(ann) changed their avatar", "\(ann) was removed", "\(ann) was banned",
                "\(ann) was unbanned",
            ].map(UserText.init))
        #expect(window.messages.allSatisfy { $0.kind == .event })
    }

    /// An encrypted reaction whose key has not arrived (its cleartext relation is an annotation) is no message, while
    /// an encrypted message waiting for its key is one, with `pending` and no text.
    @Test func anEncryptedReactionWithoutItsKeyIsNoMessage() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let reaction = UnreadEvent(
            id: try EventId("$sealed-like"), sender: UnreadFixture.alice, type: "m.room.encrypted", stateKey: nil,
            content: #"{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"AAAA","session_id":"s1","sender_key":"k","device_id":"D","m.relates_to":{"rel_type":"m.annotation","event_id":"$m1","key":"+1"}}"#)
        try await Self.place(SendHarness.room, [UnreadEvent.message("$m1"), UnreadEvent.encrypted("$sealed"), reaction], edges: try UnreadEdges.first(), in: harness)

        // Act
        let window = try #require(try await Self.messages(SendHarness.room, harness).window(.latest, limit: 10, events: false))

        // Assert
        #expect(window.messages.map(\.id) == [try EventId("$m1"), try EventId("$sealed")])
        #expect(window.messages.last?.decryption == .pending)
        #expect(window.messages.last?.text == nil)
    }

    /// An encrypted reaction taken back is no message for a program, as it was none before (owner report R19): its
    /// kept relation says it was a reaction, so it does not come back as a deleted message; a message taken back still
    /// reads as deleted.
    @Test func aRemovedEncryptedReactionIsNoMessage() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let reaction = UnreadEvent(
            id: try EventId("$sealed-like"), sender: UnreadFixture.alice, type: "m.room.encrypted", stateKey: nil,
            content: #"{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"AAAA","session_id":"s1","sender_key":"k","device_id":"D","m.relates_to":{"rel_type":"m.annotation","event_id":"$m1","key":"+1"}}"#)
        let removals = ["$sealed-like", "$gone"].enumerated().map { index, target in
            UnreadEvent(id: try! EventId("$removal-\(index)"), sender: UnreadFixture.alice, type: "m.room.redaction", stateKey: nil, content: #"{"redacts":"\#(target)"}"#)
        }
        try await Self.place(SendHarness.room, [UnreadEvent.message("$m1"), UnreadEvent.encrypted("$gone"), reaction], edges: try UnreadEdges.first(), in: harness)
        let ids = removals.map(\.id)
        try await Self.place(SendHarness.room, removals, edges: try UnreadEdges.next(since: 1, limit: 20), in: harness) { txn throws(StoreFailure) in
            _ = try RedactionCascade(eraser: NoStoredPayloads()).settle(stored: ids, room: SendHarness.room, rules: KnownRoomVersion.v11.rules, in: &txn)
        }

        // Act
        let window = try #require(try await Self.messages(SendHarness.room, harness).window(.latest, limit: 10, events: false))

        // Assert
        #expect(window.messages.map(\.id) == [try EventId("$m1"), try EventId("$gone")])
        #expect(window.messages.last?.kind == .deleted, "the redaction did not take effect")
    }

    /// Alice's message decrypted with a session from a device whose list the store does not hold (EI reads it as
    /// `notCrossSigned`) is `unverifiedDevice` of kind text with no text in the window, its arrival's parts keep its
    /// decrypted type but no text or content, and the latest-message facts say so; her clear message keeps its text.
    @Test func aMessageFromAnUnverifiedDeviceCarriesNoText() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let sealed = try await SealedSender.pendingDevice(of: UnreadFixture.alice, in: SendHarness.room, harness: harness)
        let hidden = try EventId("$hidden")
        try await Self.place(
            SendHarness.room, [UnreadEvent.message("$clear", body: "plain words"), try sealed.message("$hidden", body: "secret plans", from: UnreadFixture.alice)],
            edges: try UnreadEdges.first(), in: harness)
        try await sealed.decrypt([hidden], harness: harness)
        let account = harness.schema.store.account

        // Act
        let window = try #require(try await Self.messages(SendHarness.room, harness).window(.latest, limit: 10, events: false))
        let parts = try await harness.read { snapshot throws(StoreFailure) in try ArrivalEventReading.event(hidden, account: account, in: snapshot) }
        let latest = try await harness.read { snapshot throws(StoreFailure) in
            try SenderDeviceTrust.read(account: account, in: snapshot).latest(hidden, in: snapshot)
        }

        // Assert
        #expect(window.messages.map(\.id) == [try EventId("$clear"), hidden])
        #expect(window.messages.map(\.text) == [UserText("plain words"), nil])
        #expect(window.messages.last?.decryption == .unverifiedDevice)
        #expect(window.messages.last?.kind == .text)
        #expect(parts?.type == "m.room.message")
        #expect(parts?.decryption == .unverifiedDevice)
        #expect(parts?.text == nil)
        #expect(parts?.content == nil)
        #expect(latest?.unverifiedDevice == true)
        #expect(latest?.sender == UnreadFixture.alice)
    }

    /// Alice's message from her device she cross-signed, she being pinned but not verified (`crossSignedUnverifiedUser`),
    /// and Bob's from his cross-signed device, Bob being verified (`verified`), keep their text in the window, in their
    /// arrivals' parts and in the latest-message facts: only a device its owner has not cross-signed hides a message
    /// (the breach: reading anything short of `verified` as unverified hid the messages of every cross-signed device of
    /// a user the account has not verified, the common case).
    @Test func aMessageFromACrossSignedDeviceKeepsItsText() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let alice = try await SealedSender.crossSignedDevice(of: UnreadFixture.alice, in: SendHarness.room, verified: false, harness: harness)
        let bob = try await SealedSender.crossSignedDevice(of: UnreadFixture.bob, in: SendHarness.room, verified: true, harness: harness)
        let ids = [try EventId("$alice"), try EventId("$bob")]
        try await Self.place(
            SendHarness.room,
            [try alice.message("$alice", body: "from alice", from: UnreadFixture.alice), try bob.message("$bob", body: "from bob", from: UnreadFixture.bob)],
            edges: try UnreadEdges.first(), in: harness)
        try await alice.decrypt([ids[0]], harness: harness)
        try await bob.decrypt([ids[1]], harness: harness)
        let account = harness.schema.store.account

        // Act
        let window = try #require(try await Self.messages(SendHarness.room, harness).window(.latest, limit: 10, events: false))
        let parts = try await harness.read { snapshot throws(StoreFailure) in
            try ids.map { id throws(StoreFailure) in try ArrivalEventReading.event(id, account: account, in: snapshot) }
        }
        let latest = try await harness.read { snapshot throws(StoreFailure) in
            let trust = try SenderDeviceTrust.read(account: account, in: snapshot)
            return try ids.map { id throws(StoreFailure) in try trust.latest(id, in: snapshot) }
        }

        // Assert
        #expect(window.messages.map(\.id) == ids)
        #expect(window.messages.map(\.text) == [UserText("from alice"), UserText("from bob")])
        #expect(window.messages.map(\.decryption) == [nil, nil])
        #expect(parts.map { $0?.decryption } == [.decrypted, .decrypted])
        #expect(parts.map { $0?.text } == [UserText("from alice"), UserText("from bob")])
        #expect(latest.map { $0?.unverifiedDevice } == [false, false])
    }

    /// Alice's latest message comes from her cross-signed device; she then edits it from a device she has not
    /// cross-signed. The room's preview shows the edit's text, so the latest-message facts the listing reads say its text
    /// came from an unverified device, and the window shows the message as `unverifiedDevice` with no text (the breach:
    /// only the original's device was read, so `list_conversations` previewed the edit's text).
    @Test func anEditFromAnUnverifiedDeviceHidesTheLatestPreview() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummariesOfStoredDecryptions, binding: .bound)
        let trusted = try await SealedSender.crossSignedDevice(of: UnreadFixture.alice, in: SendHarness.room, verified: true, harness: harness)
        let untrusted = try await SealedSender.pendingDevice(of: UnreadFixture.alice, in: SendHarness.room, harness: harness)
        let original = try EventId("$original")
        let edit = try EventId("$edit")
        try await Self.place(
            SendHarness.room,
            [
                try trusted.message("$original", body: "first words", from: UnreadFixture.alice),
                try untrusted.edit("$edit", of: original, body: "changed words", from: UnreadFixture.alice),
            ], edges: try UnreadEdges.first(), in: harness
        ) { txn throws(StoreFailure) in
            try trusted.decrypt([original], harness: harness, in: &txn)
            try untrusted.decrypt([edit], harness: harness, in: &txn)
        }
        let account = harness.schema.store.account

        // Act
        let (preview, latestEvent, latest) = try await harness.read { snapshot throws(StoreFailure) -> (SummaryPreview?, EventId?, SentEventFacts?) in
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: SendHarness.room, in: snapshot), case .event(let event) = summary.latest
            else {
                return (nil, nil, nil)
            }
            return (summary.preview, event, try SenderDeviceTrust.read(account: account, in: snapshot).latest(event, in: snapshot))
        }
        let window = try #require(try await Self.messages(SendHarness.room, harness).window(.latest, limit: 10, events: false))

        // Assert
        #expect(preview == .text(UserText("changed words")))
        #expect(latestEvent == original)
        #expect(latest?.unverifiedDevice == true)
        #expect(window.messages.map(\.id) == [original])
        #expect(window.messages.first?.decryption == .unverifiedDevice)
        #expect(window.messages.first?.text == nil)
    }

    /// m1, a gap the server cannot fill (its history purged), m2, m3: the latest page is m2 and m3 with `older: more`
    /// and nothing to fill, and its older cursor reads past the gap to m1 and the start; a page after m1 is empty with
    /// `newer: more`, its newer cursor past the gap, and the page after that holds m2 and m3 with `newer: latest`; the
    /// page around m1 hands the same cursor past the gap (the breach: the page after m1 kept its cursor at m1 and said
    /// more for ever, and the latest page said `start_of_conversation` with m1 stored beyond the gap).
    @Test func aGapTheServerCannotFillIsReadPast() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        try await Self.place(SendHarness.room, [UnreadEvent.message("$m1")], edges: try UnreadEdges.first(), in: harness)
        try await Self.place(
            SendHarness.room, [UnreadEvent.message("$m2"), UnreadEvent.message("$m3")],
            edges: try UnreadEdges.next(since: 1, limit: 2, limited: .limited, prevBatch: 1), in: harness)
        let messages = Self.messages(SendHarness.room, harness)
        let gap = try #require(try await messages.window(.latest, limit: 3, events: false)?.fillable.first)
        try await Self.markUnavailable(gap, in: harness)

        // Act
        let latest = try #require(try await messages.window(.latest, limit: 3, events: false))
        let pastTheGap = try #require(latest.olderCursor)
        let older = try #require(try await messages.window(.before(pastTheGap), limit: 3, events: false))
        let afterFirst = try #require(older.newerCursor)
        let forward = try #require(try await messages.window(.after(afterFirst), limit: 3, events: false))
        let afterTheGap = try #require(forward.newerCursor)
        let beyond = try #require(try await messages.window(.after(afterTheGap), limit: 3, events: false))
        let first = try #require(try await messages.window(.around(try EventId("$m1")), limit: 1, events: false))

        // Assert
        #expect(latest.messages.map(\.id) == [try EventId("$m2"), try EventId("$m3")])
        #expect(latest.older == .more)
        #expect(latest.fillable.isEmpty)
        #expect(older.messages.map(\.id) == [try EventId("$m1")])
        #expect(older.older == .start)
        #expect(forward.messages.isEmpty)
        #expect(forward.newer == .more)
        #expect(forward.fillable.isEmpty)
        #expect(beyond.messages.map(\.id) == [try EventId("$m2"), try EventId("$m3")])
        #expect(beyond.newer == .latest)
        #expect(first.messages.map(\.id) == [try EventId("$m1")])
        #expect(first.newer == .more)
        #expect(first.newerCursor == afterTheGap)
    }

    /// m1, then a limited sync with no events leaves a gap at the live end, which the server cannot fill: the page after
    /// m1 is empty with `newer: latest` and keeps its cursor, since nothing is stored beyond that gap (a cursor past it
    /// would read an empty page saying more for ever).
    @Test func anUnfillableGapAtTheLiveEndIsTheLatest() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        try await Self.place(SendHarness.room, [UnreadEvent.message("$m1")], edges: try UnreadEdges.first(), in: harness)
        try await Self.place(SendHarness.room, [], edges: try UnreadEdges.next(since: 1, limit: 2, limited: .limited, prevBatch: 1), in: harness)
        let messages = Self.messages(SendHarness.room, harness)
        let first = try #require(try await messages.window(.around(try EventId("$m1")), limit: 1, events: false))
        let cursor = try #require(first.newerCursor)
        let gap = try #require(try await messages.window(.after(cursor), limit: 3, events: false)?.fillable.first)
        try await Self.markUnavailable(gap, in: harness)

        // Act
        let forward = try #require(try await messages.window(.after(cursor), limit: 3, events: false))

        // Assert
        #expect(forward.messages.isEmpty)
        #expect(forward.newer == .latest)
        #expect(forward.newerCursor == cursor)
        #expect(forward.fillable.isEmpty)
    }

    /// With a keyword push rule for "lunch", Alice's message saying lunch is ready mentions the user though its
    /// `m.mentions` names no one, as the timeline's mention mark shows it; her other message does not.
    @Test func aMessageThePushRulesHighlightMentionsTheUser() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let rules = Decoded<AccountDataEvent>.decode(
            from: try JSONDocument.parse(
                Array(
                    #"{"type":"m.push_rules","content":{"global":{"content":[{"rule_id":"lunch","default":false,"enabled":true,"pattern":"lunch","actions":["notify",{"set_tweak":"highlight"}]}]}}}"#
                        .utf8)
            ).root)
        try await harness.write { txn throws(StoreFailure) in
            try GlobalAccountData.write([rules], creator: IntentCreator(kinds: IntentKindRegistry()), trace: TraceID.random(), in: &txn)
        }
        try await Self.place(
            SendHarness.room, [UnreadEvent.message("$keyword", body: "lunch is ready"), UnreadEvent.message("$plain", body: "see you")],
            edges: try UnreadEdges.first(), in: harness)

        // Act
        let window = try #require(try await Self.messages(SendHarness.room, harness).window(.latest, limit: 10, events: false))

        // Assert
        #expect(window.messages.map(\.id) == [try EventId("$keyword"), try EventId("$plain")])
        #expect(window.messages.map(\.mentionsYou) == [true, false])
    }

    /// Bob then Alice wrote, then Bob changed the topic: the room's recent senders are Alice then Bob, each once, the
    /// topic change being no message.
    @Test func recentSendersAreNewestFirstAndOnce() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        try await Self.place(
            SendHarness.room,
            [
                UnreadEvent.message("$bob-1", from: UnreadFixture.bob), UnreadEvent.message("$alice-1", from: UnreadFixture.alice),
                UnreadEvent.message("$bob-2", from: UnreadFixture.bob), UnreadEvent.message("$alice-2", from: UnreadFixture.alice),
                UnreadEvent.topic("$topic", from: UnreadFixture.bob),
            ], edges: try UnreadEdges.first(), in: harness)

        // Act
        let senders = try await Self.messages(SendHarness.room, harness).recentSenders(rows: 50)

        // Assert
        #expect(senders == [UnreadFixture.alice, UnreadFixture.bob])
    }

    /// A clear message after the room's encryption event carries `notEncrypted` for a program (`ClearArrival`); one from
    /// before encryption was turned on does not.
    @Test func aClearMessageAfterEncryptionIsMarkedForAProgram() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let encryption = UnreadEvent(
            id: try EventId("$encryption"), sender: UnreadFixture.alice, type: "m.room.encryption", stateKey: "",
            content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, unsigned: nil)
        let encryptionId = try EventId("$encryption")
        try await Self.place(
            SendHarness.room, [UnreadEvent.message("$early", body: "before"), encryption, UnreadEvent.message("$late", body: "after")],
            edges: try UnreadEdges.first(), in: harness
        ) { txn throws(StoreFailure) in
            guard case .interned(let reference) = try txn.lookup(encryptionId), case .interned(let room) = try txn.lookup(SendHarness.room) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the encryption event is not stored"))
            }
            let settings = EncryptionSettings(content: RoomEncryptionContent(algorithm: .megolmV1), event: reference.nid)
            try RoomEncryptionStore.observe(.validEvent(settings), evidence: .streamStateEvent, room: SendHarness.room, nid: room, in: &txn)
        }

        // Act
        let window = try #require(try await Self.messages(SendHarness.room, harness).window(.latest, limit: 10, events: false))

        // Assert
        #expect(window.messages.map(\.id.rawValue) == ["$early", "$late"])
        #expect(window.messages.map(\.clear) == [.unmarked, .notEncrypted])
    }

    /// The messages of `room` in `harness`'s store, every room shown.
    static func messages(_ room: RoomId, _ harness: SendHarness) -> ConversationMessages {
        ConversationMessages(scope: AccountReadScope(account: harness.schema.store.account, readers: harness.readers, migrations: .empty, rooms: .everyRoom), room: VisibleRoom(resolvedByGrant: room))
    }

    /// `sender`'s member event for `target` with `content`, replacing `previous`.
    static func member(_ id: String, _ target: String, by sender: UserId, _ content: String, previous: String?) -> UnreadEvent {
        UnreadEvent(
            id: try! EventId(id), sender: sender, type: "m.room.member", stateKey: target, content: content,
            unsigned: previous.map { #"{"prev_content":\#($0)}"# })
    }

    /// Marks `gap` of the test room as one the server cannot fill, as a fill that met purged history does.
    static func markUnavailable(_ gap: GapID, in harness: SendHarness) async throws {
        try await harness.write { txn throws(StoreFailure) in
            try txn.isolated(.room(SendHarness.room)) { txn throws(StoreFailure) in
                try GapTargets.markUnavailable(gap, room: SendHarness.room, in: &txn)
            }
        }
    }

    /// Merges `events` at `room`'s live end as one sync batch with `edges`, then runs `after` in the same transaction
    /// (the decryption the placing commit does).
    static func place(
        _ room: RoomId, _ events: [UnreadEvent], edges: SyncTimelineEdges, in harness: SendHarness,
        after: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void = { _ throws(StoreFailure) in }
    ) async throws {
        let batch = try ServerOrderedBatch(room: room, events: events.map(\.batchEvent), arrival: .liveSync, edges: .sync(edges))
        try await harness.write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let evidence = ContinuityEvidence.ofSync(edges, eventCount: batch.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                _ = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
                try after(&txn)
            }
        }
    }
}
