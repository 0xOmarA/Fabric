import AppKit
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// The DMs page and its dated rows over an account seeded through sync and decryption.
@MainActor
@Suite(.scratchDirectory)
struct DirectMessageDatesTests {
    /// Every date belongs to the visible preview, including when late decryption, an edit or a hidden join changes it.
    @Test func rowsUseTheDateOfTheShownPreviewAcrossPages() async throws {
        // Arrange
        let store = try await ListsStore.make(plaintext: DecryptedRelationPlaintext())
        let late = try RoomId("!late:example.org")
        let joined = try RoomId("!joined:example.org")
        let edited = try RoomId("!edited:example.org")
        let empty = try RoomId("!empty:example.org")
        let departed = try RoomId("!departed:example.org")
        let peer = try UserId("@peer-17:example.org")
        let avatar = "mxc://example.org/peer-17"
        let recent: Int64 = 1_731_685_200_000
        let weekday: Int64 = recent - 86_400_000
        let previousWeek: Int64 = recent - 9 * 86_400_000
        let old: Int64 = recent - 12 * 86_400_000
        let creation: Int64 = 1_700_000_000_000
        try await store.joinAll([late, joined, edited, empty, departed].map { ListsRoom(room: $0, name: "", members: [peer]) })
        try await store.syncGlobalAccountData(
            type: "m.direct", content: #"{"@peer-17:example.org":["!late:example.org","!joined:example.org","!edited:example.org","!empty:example.org","!departed:example.org"]}"#)
        let encrypted = ListsMessage(
            "$encryption", in: late, from: peer, type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, at: creation, stateKey: "")
        let profile = ListsMessage(
            "$profile", in: departed, from: peer, type: "m.room.member",
            content: #"{"membership":"join","displayname":"peer-17","avatar_url":"\#(avatar)"}"#, at: old, stateKey: peer.rawValue)
        let leave = ListsMessage(
            "$leave", in: departed, from: peer, type: "m.room.member", content: #"{"membership":"leave"}"#, at: recent, stateKey: peer.rawValue)
        let join = ListsMessage(
            "$join", in: joined, from: ListsStore.me, type: "m.room.member", content: #"{"membership":"join"}"#, at: weekday, stateKey: ListsStore.me.rawValue)
        let edit = ListsMessage(
            "$edit", in: edited, from: peer, type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"* edited","m.new_content":{"msgtype":"m.text","body":"edited"},"m.relates_to":{"rel_type":"m.replace","event_id":"$original"}}"#,
            at: recent + 10)
        let secrets = try OlmAccountSecrets.generate()
        let session = try Megolm.newOutbound()
        let payload: JSONValue = ["type": "m.room.message", "content": ["msgtype": "m.text", "body": "late plaintext"], "room_id": late.jsonValue()]
        let cipher = try Megolm.encrypt(session, payload.encoded())
        let encryptedMessage = ListsMessage(
            "$late", in: late, from: peer, type: "m.room.encrypted",
            content: #"{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"\#(cipher.message.base64)","session_id":"\#(session.sessionId.value)"}"#,
            at: recent)
        try await store.sync([encryptedMessage], state: [encrypted, profile])
        try await store.sync([ListsMessage("$original", in: edited, from: peer, body: "original", at: previousWeek)])
        try await store.sync([ListsMessage("$older", in: joined, from: peer, body: "older message", at: old), join, edit])
        try await store.sync([ListsMessage("$departed", in: departed, from: peer, body: "last message", at: previousWeek - 86_400_000)], state: [leave])
        let before = try await Self.items(in: store)
        let locale = Locale(identifier: "en_US_POSIX")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        let style = RelativeTimeStyle(formatter: TimeFormatter(calendar: calendar, locale: locale))
        let now = TimeFormatter.date(of: ServerInstant(milliseconds: recent + 60_000))

        // Act
        try await Self.decrypt(try EventId("$late"), in: late, store: store, sender: peer, secrets: secrets, session: session)
        let shown = try await Self.items(in: store)
        let firstPage = try await Self.items(in: store, limit: 2)
        try await store.syncRoomAccountData(
            joined, type: "app.fabric.activity_lines", content: #"{"v":1,"kinds":{"joins_and_leaves":"always_hide"}}"#)
        let hidden = try await Self.items(in: store)
        let rows = SidebarLayout.directMessageRows(of: hidden, selected: nil, filter: SidebarFilter()).compactMap(\.item)
        let labels = rows.map { RoomListText.time(of: $0, style: style, now: now) }
        let drawnTimes = zip(rows, labels).map { item, date in
            let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 125, height: 76))
            row.configure(item, density: .standard, locale: locale, time: date, avatars: RecordingRoomAvatars())
            row.layoutSubtreeIfNeeded()
            return row.shownParts.contains { $0.part == "time" }
        }
        await store.release()

        // Assert
        #expect(before.first?.preview == .undecryptable)
        #expect(shown.first?.preview == .text(UserText("late plaintext")))
        #expect(shown.first?.directMessageDate?.timestamp == recent)
        #expect(firstPage.map(\.id) == [late, joined])
        #expect(firstPage.last?.preview == .event(.joined(.you)))
        #expect(firstPage.last?.directMessageDate?.timestamp == weekday)
        let thursday = try #require(firstPage.last)
        #expect(RoomListText.time(of: thursday, style: style, now: now) == "Yesterday")
        #expect(RoomListText.time(of: thursday, style: style, now: now.addingTimeInterval(86_400)) == "Thursday")
        #expect(rows.map(\.id) == [late, edited, departed, joined, empty])
        #expect(rows.map { $0.directMessageDate?.timestamp } == [recent, previousWeek, previousWeek - 86_400_000, old, creation])
        #expect(labels.allSatisfy { !$0.isEmpty })
        #expect(labels.last?.contains("2023") == true)
        #expect(drawnTimes.allSatisfy { $0 })
        #expect(rows.first { $0.id == edited }?.preview == .text(UserText("edited")))
        #expect(rows.first { $0.id == joined }?.preview == .text(UserText("older message")))
        #expect(rows.first { $0.id == empty }?.directMessageDate?.preview == nil)
        let former = try #require(rows.first { $0.id == departed })
        #expect(former.title == .sentence(.emptyRoom(formerMembers: [UserText("peer-17")])), "the DMs page titles it as the sidebar and the header do")
        #expect(former.personAvatar == (try MxcUri(avatar)))
    }

    /// Reads the DMs list without creating a window.
    private static func items(in store: ListsStore, limit: Int = 60) async throws -> [RoomListItem] {
        let definition = RoomListDefinition(own: ListsStore.own)
        let parameters = RoomListParameters(filter: .people, rows: PageRows(clamping: limit), locale: Locale(identifier: "en_US_POSIX"))
        let page = try await store.readers.read { snapshot throws(StoreFailure) in try definition.read(parameters, in: snapshot) }.value
        return definition.build(page, parameters: parameters, prior: .nothingShown).items
    }

    /// Records that `event` is waiting and delivers its session in a later transaction.
    private static func decrypt(
        _ event: EventId, in room: RoomId, store: ListsStore, sender: UserId, secrets: OlmAccountSecrets, session: MegolmOutboundState
    ) async throws {
        let stored = StoredEncryptedEvents()
        let service = DecryptionService(
            device: ListsStore.own, creator: IntentCreator(kinds: IntentKindRegistry()),
            sources: DecryptionSources(events: stored, membership: HistoryVisibilityMembership(account: ListsStore.me), relevance: LedgerRelevance(), backup: NoKeyBackup()),
            requests: .none)
        _ = try await store.writer.write(.commandImport(TraceID.random()), context: store.context) { txn throws(StoreFailure) in
            guard case .interned(let reference) = try txn.lookup(event) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "missing encrypted fixture event"))
            }
            let events = try stored.encryptedEvents([reference.nid], in: txn).map(\.event)
            _ = try service.decryptRoomEvents(events, room: room, prepared: .none, in: &txn)
        }
        let state = try Megolm.inbound(importing: try Megolm.export(Megolm.inbound(fromOutbound: session), at: MessageIndex(0)))
        let curve = secrets.identityKey.publicKey
        let signing = secrets.signingKey.publicKey
        _ = try await store.writer.write(.commandImport(TraceID.random()), context: store.context) { txn throws(StoreFailure) in
            let origin = InboundSender(curve: curve, user: try txn.intern(sender), claimedEd25519: signing)
            let evidence = SenderEvidence.pendingDevice(curve25519: curve, claimedEd25519: signing)
            _ = try service.deliver(
                [InboundCopy(state: state, room: try txn.intern(room), sender: origin, provenance: .direct(evidence), sharedHistory: .notShared)], in: &txn)
        }
    }
}
