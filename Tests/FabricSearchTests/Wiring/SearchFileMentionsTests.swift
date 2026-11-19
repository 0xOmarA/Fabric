import FabricAccount
import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricNotify
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Testing
@testable import FabricSearchEngine
@testable import FabricSearchWiring

/// Self-mentions read from the real account store and the existing sealed search file.
@Suite(.scratchDirectory)
struct SearchFileMentionsTests {
    /// A joined room with the test account's current display name.
    static var room: RoomId {
        guard let room = try? RoomId("!search-mentions:example.org") else {
            preconditionFailure("The fixture room ID must be valid")
        }
        return room
    }

    /// The search account.
    static let account = TestIDs.user("@jordan:example.org")

    /// A sender whose user ID differs from the account's, and who owns the test room.
    static let sender = TestIDs.user("@composer:example.org")

    /// The other user a fixture's structured mention names.
    static let other = TestIDs.user("@someone:example.org")

    /// The held event must highlight under the same rule as Mentions. A name quoted by a message mentioning a
    /// different user, or a room mention lacking sender permission, must not enter the result set.
    @Test func heldMentionsUseStructuredMetadataAndRoomPermission() async throws {
        // Arrange
        let file = try await Self.open()
        try await Self.setRoomPower(in: file, room: Self.room)
        let me = Self.message("explicit-self", body: "Review the budget", mentions: [Self.account], at: 8)
        let other = Self.message("explicit-other", body: "Tell Jordan about the budget", mentions: [Self.other], at: 9)
        let room = Self.message("allowed-room", body: "Room update", roomMention: true, at: 10)
        let denied = Self.message("denied-room", body: "Room update", sender: Self.other, roomMention: true, at: 11)
        try await file.store.store([me, other, room, denied], in: Self.room)
        try await Self.writeAlreadyIndexed(file)
        let pager = Self.pager(file)

        // Act
        let answer = try await Self.page(pager)

        // Assert
        #expect(answer.hits.map(\.event) == [room.id, me.id])
        #expect(answer.hits.allSatisfy { !$0.olderMention })
        await file.close()
    }

    /// A name by itself is eligible only behind the ledger floor. Explicit mentions of someone else still win over
    /// their body there, and a partial word must never match.
    @Test func aWholeNameOutsideAFullLedgerIsApproximate() async throws {
        // Arrange
        let file = try await Self.open()
        try await Self.setRoomPower(in: file, room: Self.room)
        let body = "Could Jordan help?"
        let inside = Self.message("inside-name", body: body, at: 200)
        let older = Self.message("older-name", body: body, at: 90)
        let substring = Self.message("partial-name", body: "The Jordanian flight arrives soon", at: 89)
        let elsewhere = Self.message("older-other", body: "Tell Jordan", mentions: [Self.other], at: 88)
        let userID = Self.message("older-id", body: "Tell \(Self.account.rawValue), please", at: 87)
        let olderRoom = Self.message("older-room", body: "News for @room", at: 86)
        let deniedRoom = Self.message("older-denied-room", body: "News for @room", sender: Self.other, at: 85)
        try await file.store.store([inside, older, substring, elsewhere, userID, olderRoom, deniedRoom], in: Self.room)
        try await Self.writeAlreadyIndexed(file)
        try await Self.seedLedger(in: file, stride: 1, firstTime: 100, kept: false)
        let pager = Self.pager(file)

        // Act
        let answer = try await Self.page(pager)

        // Assert
        #expect(answer.hits.map(\.event) == [older.id, userID.id, olderRoom.id])
        #expect(answer.hits.allSatisfy { $0.olderMention })
        await file.close()
    }

    /// A sealed payload supplies the structured mention as soon as the event can be read. A mention in ciphertext
    /// is not inferred from an undecrypted envelope.
    @Test func aDecryptedMentionUsesTheStoredPlaintext() async throws {
        // Arrange
        let file = try await Self.open()
        let event = TestEvent.encrypted("encrypted-mention", at: 300)
        let plaintext: JSONValue = [
            "msgtype": "m.text", "body": "Read the sealed message",
            "m.mentions": ["user_ids": [.string(Self.account.rawValue)]],
        ]
        try await file.store.store([event], in: Self.room)
        let pager = Self.pager(file)
        let before = try await Self.page(pager)

        // Act
        try await Self.recordDecryption(of: event, plaintext: plaintext, in: file)
        try await Self.writeAlreadyIndexed(file)
        let after = try await Self.page(pager)

        // Assert
        #expect(before.hits.isEmpty)
        #expect(after.hits.map(\.event) == [event.id])
        #expect(after.hits.first?.olderMention == false)
        await file.close()
    }

    /// The retained ledger can confirm an evicted highlight, but an unrecorded evicted name inside its time window
    /// is not evidence. An evicted name before the known window is eligible even if the ledger is not full.
    @Test func evictedMessagesUseTheLedgersReach() async throws {
        // Arrange
        let file = try await Self.open()
        let exact = Self.message("evicted-exact", body: "Read the budget", at: 110)
        let inside = Self.message("evicted-inside", body: "Jordan at eleven", at: 109)
        let older = Self.message("evicted-older", body: "Ask Jordan", at: 99)
        let events = [exact, inside, older]
        try await file.store.store(events, in: Self.room)
        try await Self.writeAlreadyIndexed(file)
        try await file.store.write { txn throws(StoreFailure) in
            let room = try txn.intern(Self.room)
            for event in events {
                try SearchKeptRows.keep(event.id, room: room, version: SearchStore.version(event.raw, decryption: []), in: &txn)
            }
            for (event, time) in [(exact.id, exact.timestamp), (TestIDs.event("ledger-floor"), 100)] {
                try txn.execute(MentionTestLedger.insert, Parameters(room, event.rawValue, time), effect: .bookkeeping)
            }
        }
        try await file.store.evict(events, in: Self.room)
        let pager = Self.pager(file)

        // Act
        let answer = try await Self.page(pager)

        // Assert
        #expect(answer.hits.map(\.event) == [exact.id, older.id])
        #expect(answer.hits.map(\.olderMention) == [false, true])
        #expect(answer.hits.allSatisfy { $0.standing.event == .evicted })
        await file.close()
    }

    /// A sender, conversation, and date range each remove a different would-be match. All three combine with the
    /// exact filter before the page and its counts are built.
    @Test func mentionsCombineWithConversationSenderAndDate() async throws {
        // Arrange
        let file = try await Self.open()
        let otherRoom = try RoomId("!search-mentions-other:example.org")
        try await file.store.setRoom(otherRoom, own: .joined)
        let me = [Self.account]
        let wanted = Self.message("fits", body: "wanted", mentions: me, at: 300)
        let wrongDate = Self.message("wrong-time", body: "wrong time", mentions: me, at: 200)
        let wrongSender = Self.message("wrong-sender", body: "wrong sender", sender: Self.other, mentions: me, at: 310)
        let wrongRoom = Self.message("wrong-room", body: "wrong room", mentions: me, at: 320)
        try await file.store.store([wanted, wrongDate, wrongSender], in: Self.room)
        try await file.store.store([wrongRoom], in: otherRoom)
        try await Self.writeAlreadyIndexed(file)
        let filter = Q.all(Q.require(.mentions(Self.account)), Q.require(.conversation([Self.room])),
            Q.require(.sender(Self.sender)), Q.require(.time(notBefore: 250, before: 350)))
        let request = Self.request(query: filter, sort: .oldest)
        let pager = Self.pager(file)

        // Act
        let answer = try await Self.page(pager, request: request)
        let counts = try await pager.counts(request)

        // Assert
        #expect(answer.hits.map(\.event) == [wanted.id])
        #expect(counts?.total == 1)
        #expect(counts?.conversations == [Self.room: 1])
        #expect(counts?.senders == [Self.sender: 1])
        await file.close()
    }

    /// All 5,000 retained highlights page across the search file once, including the oldest match.
    @Test func aFullLedgerPagesInOrderWithoutGapsOrRepeats() async throws {
        // Arrange
        let file = try await Self.open()
        try await Self.seedLedger(in: file, stride: 1, firstTime: 1, kept: true)
        try Self.seedSearchFile(file, documents: 5_000)
        let pager = Self.pager(file)

        // Act
        let read = try await Self.walk(pager, sort: .newest)

        // Assert
        #expect(read.events == (1...5_000).reversed().map(Self.fixtureID))
        await file.close()
    }

    /// Opens the same account modules the app needs for ledger and decrypted-event reads.
    static func open() async throws -> OpenedSearchFile {
        let file = try await OpenedSearchFile.make(extra: [AccountModule.self, E2EEModule.self, NotifyModule.self])
        try await file.store.setRoom(Self.room, own: .joined, members: [
            TestMember(user: Self.account, membership: "join", displayName: "Jordan"),
            TestMember(user: Self.sender, membership: "join", displayName: "Sender"),
        ])
        return file
    }

    /// A real search file pager, with ages from the fixture's clock.
    static func pager(_ file: OpenedSearchFile) -> any MessageSearchPaging {
        SearchFileEngines(now: { SearchStore.receiveLimit.milliseconds }).account(file.parts(user: Self.account)).pager()
    }

    /// The structured self-mentions query, optionally with extra filters and a continuation.
    static func request(
        query: StructuredQuery = Q.all(Q.require(.mentions(account))), sort: SearchSort = .newest, after: MessagePageCursor? = nil
    ) -> MessagePageRequest {
        MessagePageRequest(typed: UserText("mentions:me"), query: query, sort: sort, scope: .account, visible: .everything, after: after, sequence: 1)
    }

    /// A page that answered, or a fixture failure.
    static func page(_ pager: any MessageSearchPaging, request: MessagePageRequest = request()) async throws -> MessagePageAnswer {
        let outcome = try await pager.page(request)
        guard case .page(let answer) = outcome else {
            throw SearchStoreError.superseded
        }
        return answer
    }

    /// A message with optional explicit mention metadata.
    static func message(
        _ id: String, body: String, sender: UserId = sender, mentions: [UserId]? = nil, roomMention: Bool = false, at time: Int64
    ) -> TestEvent {
        let content: JSONValue = if mentions == nil && !roomMention {
            ["msgtype": "m.text", "body": .string(body)]
        } else {
            ["msgtype": "m.text", "body": .string(body),
                "m.mentions": ["user_ids": .array((mentions ?? []).map { .string($0.rawValue) }), "room": .bool(roomMention)]]
        }
        return TestEvent(id: TestIDs.event(id), type: "m.room.message", sender: sender, timestamp: time, content: content)
    }

    /// The search writer populates the existing file, using its unchanged writer and schema.
    static func writeAlreadyIndexed(_ file: OpenedSearchFile) async throws {
        let live = SearchFileWriterParts().liveIndex(
            readers: file.store.readers, file: try file.handle.writerConnection(), ownUser: Self.account, plaintext: file.store.plaintext,
            analyzer: SearchAnalyzer(forms: SystemWordForms()), clock: FixedSearchReceiveClock(SearchStore.receiveLimit))
        _ = try await live.recover()
        let move = SearchMove(
            readers: file.store.readers,
            writer: SearchFileMoveWriter(live: live, readers: file.handle.file.readers, salt: file.salt, store: SearchStoreState(file.store)),
            me: Self.account)
        while try await move.step(first: [Self.room]) != .finished {
            // Each step makes another batch searchable.
        }
    }

    /// Stores an actual sealed payload for the read-side classifier, along with the version and writer fixture's
    /// decryption mark, just as a late key makes an effective event searchable.
    static func recordDecryption(of event: TestEvent, plaintext: JSONValue, in file: OpenedSearchFile) async throws {
        let session = try FabricCore.MegolmSessionId("mention-session")
        let curve = try Curve25519PublicKey(validating: [9] + Array(repeating: 0, count: 31))
        let signing = try Ed25519PublicKey(validating: [0x58] + Array(repeating: 0x66, count: 31))
        let payloadJSON: JSONValue = ["type": "m.room.message", "content": plaintext]
        let payload = DecryptedPayload(bytes: SecretBytes(payloadJSON.encoded()))
        let evidence = SenderEvidence.pendingDevice(curve25519: curve, claimedEd25519: signing)
        try await file.store.write { txn throws(StoreFailure) in
            let room = try txn.intern(Self.room)
            let sender = try txn.intern(event.sender)
            let reference = try txn.intern(event.id, receivedIn: room)
            try txn.execute(
                MentionTestSession.insert, Parameters(session.rawValue, room, sender, curve.bytes, signing.bytes), effect: .bookkeeping)
            let row = NewDecryptedEvent(
                event: reference.nid, room: room, session: session, index: MessageIndex(0),
                payload: payload, sender: RecordedSender(evidence: evidence, binding: .eventSender))
            try DecryptedEventStore.record(row, scope: .event(Self.room, event.id), in: &txn)
        }
        try await file.store.decrypt(event, in: Self.room, content: plaintext)
    }

    /// Supplies the stored create and power events. Only the creator has permission to notify the room.
    static func setRoomPower(in file: OpenedSearchFile, room: RoomId) async throws {
        let creation = TestEvent(
            id: TestIDs.event("mentions-creation"), type: "m.room.create", sender: sender, timestamp: 1,
            content: ["room_version": "10", "creator": .string(sender.rawValue)])
        let power = TestEvent(
            id: TestIDs.event("mentions-power"), type: "m.room.power_levels", sender: sender, timestamp: 2,
            content: ["users": .object([JSONKey(sender.rawValue): 100]), "notifications": ["room": 50]])
        try await file.store.write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            for event in [creation, power] {
                let reference = try txn.intern(event.id, receivedIn: roomNid)
                let author = try txn.intern(event.sender)
                try txn.execute(
                    StateEventWrite.event,
                    Parameters(reference.nid, roomNid, author, event.type, "", event.raw, Int64(event.raw.count)), effect: .bookkeeping)
                try txn.execute(CurrentStateWrite.current, Parameters(roomNid, event.type, "", reference.nid), effect: .bookkeeping)
            }
        }
    }

    /// The synthetic event ID shared by the ledger, kept facts, and the search file.
    static func fixtureID(_ index: Int) -> EventId { TestIDs.event("mention-fixture-\(index)") }

    /// Seeds the normal retention limit without ever sending or fetching a message. Each event can be retained
    /// after eviction when it is among the indexed synthetic messages.
    static func seedLedger(in file: OpenedSearchFile, stride: Int, firstTime: Int64, kept: Bool) async throws {
        try await file.store.write { txn throws(StoreFailure) in
            let room = try txn.intern(Self.room)
            for ordinal in 0..<5_000 {
                let event = fixtureID((ordinal + 1) * stride)
                let time = firstTime + Int64(ordinal * stride)
                try txn.execute(MentionTestLedger.insert, Parameters(room, event.rawValue, time), effect: .bookkeeping)
                if kept {
                    try SearchKeptRows.keep(event, room: room, version: [1], in: &txn)
                }
            }
        }
    }

    /// Populates the same filter-only tables the real reader walks, using the sealed attachment.
    static func seedSearchFile(_ file: OpenedSearchFile, documents: Int) throws {
        try file.execute(
            """
            WITH RECURSIVE documents(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM documents WHERE n < \(documents))
            INSERT INTO search.search_record (doc_id, event_id, room_id, sender_id, kinds, content_version, text, analysis)
            SELECT n << 16, '$mention-fixture-' || n, '\(room.rawValue)', '\(sender.rawValue)', 0, X'01',
                   'Notes on tomorrow''s production release', 1 FROM documents
            """)
    }

    /// Walks every page while timing only the request. The count ceiling also makes a repeated cursor fail promptly.
    static func walk(_ pager: any MessageSearchPaging, sort: SearchSort) async throws -> (events: [EventId], durations: [Duration]) {
        var cursor: MessagePageCursor?
        var events: [EventId] = []
        var durations: [Duration] = []
        repeat {
            let request = Self.request(sort: sort, after: cursor)
            let start = ContinuousClock.now
            let answer = try await page(pager, request: request)
            durations.append(start.duration(to: .now))
            events += answer.hits.map(\.event)
            cursor = answer.next
        } while cursor != nil && events.count <= 5_000 && durations.count < 300
        try #require(cursor == nil)
        return (events, durations)
    }
}

/// Writes the same highlight records the tab reads.
private enum MentionTestLedger: StoreStatement {
    /// Adds one highlight.
    case insert

    /// The room, event ID, and origin time.
    typealias Bindings = Parameters<RoomNid, String, Int64>

    /// The fixture's highlight without a thread.
    var sql: StaticString {
        "INSERT INTO notify_history (room_nid, event_id, thread_kind, kind, origin_ts) VALUES (?1, ?2, 1, 1, ?3)"
    }

    /// The notification ledger's tables.
    var module: SchemaModuleID { .notify }
}

/// The session metadata the decryption reader requires for a fixture payload.
private enum MentionTestSession: StoreStatement {
    /// A locally trusted, already decrypted fixture session.
    case insert

    /// Session and room IDs, sender, and public keys.
    typealias Bindings = Parameters<String, RoomNid, UserNid, [UInt8], [UInt8]>

    /// The reader needs the session's provenance; the fixture never opens the ratchet.
    var sql: StaticString {
        """
        INSERT INTO inbound_megolm
          (session_id, room_nid, sender_user_nid, sender_curve, claimed_ed25519, signing_key,
           first_index, ratchet, capability, provenance, provenance_ref, shared_history, row_version)
        VALUES (?1, ?2, ?3, ?4, ?5, ?5, 0, X'', 2, 2, X'7B7D', 1, 1)
        """
    }

    /// The encrypted store's tables.
    var module: SchemaModuleID { .e2ee }
}

/// Page timings for 5,000 retained highlight IDs spread through 100,000 searchable messages, using the sealed file
/// and the normal authority checks. This report runs separately from correctness tests.
@Suite(.scratchDirectory, .serialized, .reportRun)
struct SearchFileMentionsPagingReportTests {
    /// Measures every page in all three orders and verifies that each order returns the complete ledger.
    @Test func sealedFileMentionsPagingReport() async throws {
        // Arrange
        let file = try await SearchFileMentionsTests.open()
        try await SearchFileMentionsTests.seedLedger(in: file, stride: 20, firstTime: 20, kept: true)
        try SearchFileMentionsTests.seedSearchFile(file, documents: 100_000)
        let pager = SearchFileMentionsTests.pager(file)
        let expected = (1...5_000).map { SearchFileMentionsTests.fixtureID($0 * 20) }

        // Act
        let newest = try await SearchFileMentionsTests.walk(pager, sort: .newest)
        let oldest = try await SearchFileMentionsTests.walk(pager, sort: .oldest)
        let relevant = try await SearchFileMentionsTests.walk(pager, sort: .relevance)

        // Assert
        #expect(newest.events == Array(expected.reversed()))
        #expect(oldest.events == expected)
        #expect(relevant.events == Array(expected.reversed()))
        for (order, durations) in [("newest", newest.durations), ("oldest", oldest.durations), ("relevance", relevant.durations)] {
            let ordered = durations.sorted()
            let median = ordered[ordered.count / 2]
            let p95 = ordered[(ordered.count - 1) * 95 / 100]
            let maximum = ordered.last ?? .zero
            print("SEARCH-MENTIONS \(order): \(ordered.count) pages, median \(median), p95 \(p95), max \(maximum)")
        }
        await file.close()
    }
}
