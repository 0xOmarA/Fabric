import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Mentions found in history (DESIGN.md 3.5.6 "Older mentions"): a message that becomes readable on this Mac without being
/// a candidate (stored by the first sign-in's sync, paged back into, filled into a gap, placed in an island, or decrypted
/// late by a key from the backup, a keys file or another device) is decided by the rule a message arriving now is, and a
/// mention gets a highlight record and nothing else: no candidate, no notification, so it never notifies.
@Suite(.scratchDirectory)
struct HistoryMentionTests {
    /// Bob.
    static let bob = try! UserId("@bob:example.org")
    /// The room.
    static let room = try! RoomId("!secret:example.org")

    /// The content of a message that mentions the user by `m.mentions`.
    static let mentioning: JSONValue = ["msgtype": "m.text", "body": "can you check?", "m.mentions": ["user_ids": [.string(LedgerFixture.me.rawValue)]]]

    /// The first sync of a new sign-in stores a clear mention, a plain message and the user's own mention: the mention is
    /// recorded as a highlight, the others are not, and nothing becomes a candidate or a notification.
    @Test func theFirstSyncsMentionIsRecordedAndNothingNotifies() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])

        // Act
        try await fixture.sync(
            Self.room,
            [
                .text("$mention", from: Self.bob, "look", mentions: [LedgerFixture.me]), .text("$plain", from: Self.bob, "hello"),
                .text("$own", from: LedgerFixture.me, "me", mentions: [LedgerFixture.me]),
            ],
            limited: true, origin: LedgerOrigins.initialSkeleton())
        let stored = try await fixture.historyRows()
        let candidates = try await fixture.candidates(Self.room)
        let presented = try await fixture.presented()

        // Assert
        #expect(stored == ["$mention highlight"])
        #expect(candidates.isEmpty)
        #expect(presented.isEmpty)
        await fixture.release()
    }

    /// An encrypted mention the first sync stored undecryptable has no record; once a key decrypts it, by whichever way
    /// the key came, it is recorded as a highlight, with no candidate and no notification.
    @Test(arguments: KeyArrival.allCases) func anEncryptedMentionIsRecordedOnceItsKeyDecryptsIt(_ arrival: KeyArrival) async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.encrypted("$sealed", from: Self.bob), .text("$after", from: Self.bob, "later")], limited: true, origin: LedgerOrigins.initialSkeleton())
        let waiting = try await fixture.historyRows()

        // Act
        try await fixture.decrypt(Self.room, try EventId("$sealed"), type: "m.room.message", content: Self.mentioning, origin: arrival.origin)
        let stored = try await fixture.historyRows()
        let candidates = try await fixture.candidates(Self.room)
        let presented = try await fixture.presented()

        // Assert
        #expect(waiting.isEmpty)
        #expect(stored == ["$sealed highlight"])
        #expect(candidates.isEmpty)
        #expect(presented.isEmpty)
        await fixture.release()
    }

    /// History paged into the first sync's gap, below the horizon, by scrolling back or by a gap's fill: a clear mention
    /// and one decrypted as it is stored are recorded, a plain message is not, and nothing becomes a candidate.
    @Test(arguments: PageKind.allCases) func historyPagedBackIsCheckedForMentions(_ kind: PageKind) async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$newest", from: Self.bob, "now")], limited: true, origin: LedgerOrigins.initialSkeleton())
        let gap = try #require(try await fixture.gaps(Self.room).first)
        try await fixture.prepareDecryption(of: "$sealed", type: "m.room.message", content: Self.mentioning)

        // Act
        try await fixture.page(
            Self.room, gap: gap,
            [
                .text("$clear", from: Self.bob, "old", mentions: [LedgerFixture.me]), .encrypted("$sealed", from: Self.bob),
                .text("$plain", from: Self.bob, "older still"),
            ],
            closing: false, origin: kind.origin(Self.room))
        let stored = try await fixture.historyRows()
        let candidates = try await fixture.candidates(Self.room)
        let presented = try await fixture.presented()

        // Assert
        #expect(stored.sorted() == ["$clear highlight", "$sealed highlight"])
        #expect(candidates.isEmpty)
        #expect(presented.isEmpty)
        await fixture.release()
    }

    /// A jump to an older message places it in an island, outside the main timeline the horizon governs: a mention there is
    /// recorded, without a candidate.
    @Test func aMentionInAnIslandIsRecorded() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$newest", from: Self.bob, "now")], limited: true, origin: LedgerOrigins.initialSkeleton())

        // Act
        try await fixture.island(
            Self.room, [.text("$before", from: Self.bob, "context"), .text("$focus", from: Self.bob, "there", mentions: [LedgerFixture.me])],
            focus: try EventId("$focus"))
        let stored = try await fixture.historyRows()
        let candidates = try await fixture.candidates(Self.room)

        // Assert
        #expect(stored == ["$focus highlight"])
        #expect(candidates.isEmpty)
        await fixture.release()
    }

    /// A mention in a thread, found in history, opens the thread at its root.
    @Test func aThreadReplyFoundInHistoryOpensItsThread() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let root = try EventId("$root")

        // Act
        try await fixture.sync(
            Self.room,
            [.text("$root", from: Self.bob, "topic"), .text("$reply", from: Self.bob, "in the thread", mentions: [LedgerFixture.me], thread: root)],
            limited: true, origin: LedgerOrigins.initialSkeleton())
        let highlights = try await fixture.highlights(.every)

        // Assert
        #expect(highlights.map(\.event.rawValue) == ["$reply"])
        #expect(highlights.first?.thread == .thread(root: root))
        await fixture.release()
    }

    /// The person's own keyword rule decides in history as it does live: a message of the first sync with the keyword is
    /// a mention, one without it is not.
    @Test func aKeywordOfThePersonsRulesIsAMentionInHistory() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let keyword: JSONValue = [
            "rule_id": "deploy", "default": false, "enabled": true, "pattern": "deploy", "actions": ["notify", ["set_tweak": "highlight"]],
        ]
        try await fixture.writeRules(["global": ["content": [keyword]]])
        try await fixture.createRoom(Self.room, members: [Self.bob])

        // Act
        try await fixture.sync(
            Self.room, [.text("$keyword", from: Self.bob, "the deploy is done"), .text("$other", from: Self.bob, "lunch is done")], limited: true,
            origin: LedgerOrigins.initialSkeleton())
        let stored = try await fixture.historyRows()

        // Assert
        #expect(stored == ["$keyword highlight"])
        await fixture.release()
    }

    /// A message this Mac cannot decrypt is never a mention, even under the person's rule that highlights everything in the
    /// conversation: its envelope is not the message. Once decrypted, the rule makes it one.
    @Test func anUndecryptableMessageIsAMentionOnlyOnceDecrypted() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let everything: JSONValue = [
            "rule_id": "everything", "default": false, "enabled": true,
            "conditions": [["kind": "event_match", "key": "room_id", "pattern": .string(Self.room.rawValue)]],
            "actions": ["notify", ["set_tweak": "highlight"]],
        ]
        try await fixture.writeRules(["global": ["override": [everything]]])
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.encrypted("$sealed", from: Self.bob)], limited: true, origin: LedgerOrigins.initialSkeleton())
        let sealed = try await fixture.historyRows()

        // Act
        try await fixture.decrypt(Self.room, try EventId("$sealed"), type: "m.room.message", content: ["msgtype": "m.text", "body": "plain words"])
        let stored = try await fixture.historyRows()

        // Assert
        #expect(sealed.isEmpty)
        #expect(stored == ["$sealed highlight"])
        await fixture.release()
    }

    /// History from before the user joined holds no mention of them, as a server pushes nothing to them from then: a
    /// mention before their invite, and one between invite and join, are not recorded, one after the join is. Where the
    /// nearest own member event stored after a mention is a change of display name while joined, the user was joined
    /// already, and the mention is recorded.
    @Test func historyBeforeTheUserJoinedHoldsNoMention() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let renamed = try RoomId("!renamed:example.org")
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.createRoom(renamed, members: [Self.bob])

        // Act
        try await fixture.sync(
            Self.room,
            [
                .text("$beforeInvite", from: Self.bob, "ask her", mentions: [LedgerFixture.me]), .member("$invite", user: LedgerFixture.me, "invite"),
                .text("$invited", from: Self.bob, "are you coming?", mentions: [LedgerFixture.me]),
                .member("$join", user: LedgerFixture.me, "join", previous: "invite"),
                .text("$joined", from: Self.bob, "welcome", mentions: [LedgerFixture.me]),
            ],
            limited: true, origin: LedgerOrigins.initialSkeleton())
        try await fixture.sync(
            renamed,
            [
                .text("$earlier", from: Self.bob, "a while ago", mentions: [LedgerFixture.me]),
                .member("$rename", user: LedgerFixture.me, "join", previous: "join", name: "New name"),
            ],
            limited: true, origin: LedgerOrigins.initialSkeleton())
        let stored = try await fixture.historyRows()

        // Assert
        #expect(stored.sorted() == ["$earlier highlight", "$joined highlight"])
        await fixture.release()
    }

    /// A message deleted before this Mac could read it is never recorded, even under a rule that highlights every event
    /// of the conversation: its stripped envelope is not a mention.
    @Test func aDeletedMessageIsNeverRecorded() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let everything: JSONValue = [
            "rule_id": "everything", "default": false, "enabled": true,
            "conditions": [["kind": "event_match", "key": "room_id", "pattern": .string(Self.room.rawValue)]],
            "actions": ["notify", ["set_tweak": "highlight"]],
        ]
        try await fixture.writeRules(["global": ["override": [everything]]])
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.encrypted("$sealed", from: Self.bob)], limited: true, origin: LedgerOrigins.initialSkeleton())
        try await fixture.redact(Self.room, try EventId("$sealed"))

        // Act
        try await fixture.decrypt(Self.room, try EventId("$sealed"), type: "m.room.message", content: Self.mentioning)
        let stored = try await fixture.historyRows()

        // Assert
        #expect(stored.isEmpty)
        await fixture.release()
    }

    /// A conversation the user left records no mention found in its history: there is nowhere to open it.
    @Test func aConversationTheUserLeftRecordsNothing() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.encrypted("$sealed", from: Self.bob)], limited: true, origin: LedgerOrigins.initialSkeleton())
        try await fixture.setMembership(Self.room, .left, epoch: 1)

        // Act
        try await fixture.decrypt(Self.room, try EventId("$sealed"), type: "m.room.message", content: Self.mentioning)
        let stored = try await fixture.historyRows()

        // Assert
        #expect(stored.isEmpty)
        await fixture.release()
    }

    /// A mention the history holds already is listed once: a live encrypted mention recorded when it decrypted, its
    /// candidate pruned since, decrypted again (a later key's re-decryption) keeps its one record.
    @Test func aMentionAlreadyRecordedIsRecordedOnce() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.encrypted("$e1", from: Self.bob)], origin: LedgerOrigins.live())
        try await fixture.decrypt(Self.room, try EventId("$e1"), type: "m.room.message", content: Self.mentioning)
        try await fixture.receipt(Self.room, at: try EventId("$e1"))
        try await fixture.prune(retainedDecisions: 0, retainedCommits: 0)
        let pruned = try await fixture.candidates(Self.room)

        // Act
        try await fixture.decrypt(Self.room, try EventId("$e1"), type: "m.room.message", content: Self.mentioning, origin: KeyArrival.backup.origin)
        let stored = try await fixture.historyRows()

        // Assert
        #expect(pruned.isEmpty)
        #expect(stored == ["$e1 highlight"])
        await fixture.release()
    }
}

/// How a late key reaches this Mac, as the commit that decrypts with it is made.
enum KeyArrival: CaseIterable, Sendable, CustomTestStringConvertible {
    /// From the key backup, after the recovery key was entered: the restore job's commit.
    case backup
    /// Waiting events decrypted in chunks after a key was stored: the re-decryption job's commit.
    case redecryption
    /// From an imported keys file: a command's commit.
    case keysFile
    /// From another device, in a sync batch.
    case anotherDevice

    /// The commit origin.
    var origin: CommitOrigin {
        switch self {
        case .backup: .job(JobName("e2ee.backupRestore"), .random())
        case .redecryption: .job(JobName("e2ee.redecrypt"), .random())
        case .keysFile: .commandImport(.random())
        case .anotherDevice: LedgerOrigins.live(since: "s2")
        }
    }

    /// The name in the test's arguments.
    var testDescription: String {
        "\(self)"
    }
}

/// How older history is paged into a gap.
enum PageKind: CaseIterable, Sendable, CustomTestStringConvertible {
    /// The person scrolled back to the gap.
    case scrolledBack
    /// The ledger's own gap fill.
    case gapFill
    /// A page for the unread count or search.
    case otherPagination

    /// The commit origin for `room`.
    func origin(_ room: RoomId) -> CommitOrigin {
        switch self {
        case .scrolledBack: LedgerOrigins.visibleGap(room)
        case .gapFill: LedgerOrigins.gapFill
        case .otherPagination: .pagination(.random(), .unreadPrefetch)
        }
    }

    /// The name in the test's arguments.
    var testDescription: String {
        "\(self)"
    }
}

extension LedgerFixture {
    /// Stores `rules` as the user's `m.push_rules`.
    func writeRules(_ rules: JSONValue) async throws {
        try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(TestRulesWrite.global, rules.encoded(), effect: .changes([.pushRules: [.account]]))
        }
    }

    /// Makes `event`, once stored, decrypt to `type` and `content` as EI would decrypt it in the commit that stores it.
    func prepareDecryption(of event: String, type: String, content: JSONValue) async throws {
        let id = try EventId(event)
        let nid = try await write(.commandImport(.random())) { txn throws(StoreFailure) -> EventNid in
            let room = try txn.intern(HistoryMentionTests.room)
            return try txn.intern(id, receivedIn: room).nid
        }
        plaintext.decrypt(nid, type: type, content: content)
    }
}
