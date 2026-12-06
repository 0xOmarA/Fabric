import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// The account's activity line choices (DESIGN 3.8.8.3, 3.8.8.6; DC 13.3): `app.fabric.activity_lines` global and per
/// room as shared-document edits, how a conversation's override and Settings combine, what the store reads with the
/// pending edits, and the payload version an older build holds unread.
@Suite(.scratchDirectory)
struct ActivityLinesDocumentTests {
    /// The room the conversation edits are of.
    static let room = try! RoomId("!design:example.org")

    /// A conversation's edit sets and removes only the kinds it names: another device's kinds, a kind a newer build added
    /// and an unknown top-level key stay as they were, and the document is written at version 1.
    @Test func roomEditTouchesOnlyItsKinds() throws {
        // Arrange
        let edit = try KeyedDocumentEdit(.roomActivityLines(Self.room, .set([.joinsAndLeaves: ActivityLineOverride?.none, .profileChanges: .alwaysHide])))
        let latest = try Self.object(
            #"{"v":1,"kinds":{"joins_and_leaves":"always_show","pins":"always_hide","future_kind":"always_hide"},"x.other":true}"#)

        // Act
        let merged = SharedDocumentMerge.merge(edit, onto: .present(latest), policy: .waitForUser)

        // Assert
        #expect(edit.key == SharedDocumentKey.roomAccountData(Self.room, try EventType("app.fabric.activity_lines")))
        guard case .write(.content(let written)) = merged else {
            Issue.record("no write: \(merged)")
            return
        }
        #expect(written["x.other"] == .bool(true))
        #expect(written["v"] == .number(JSONNumber(1)))
        #expect(
            written["kinds"]
                == .object(try Self.object(#"{"pins":"always_hide","future_kind":"always_hide","profile_changes":"always_hide"}"#)))
        #expect(SharedDocumentMerge.isEffectPresent(edit, in: .present(written)))
    }

    /// Two Macs of one account saving different kinds of one conversation, each merged onto the copy the other wrote, end
    /// with both kinds: neither write loses the other's (DC 13.2's latest copy plus the patch).
    @Test func twoMacsEditingOneConversationKeepBothChoices() throws {
        // Arrange
        let first = try KeyedDocumentEdit(.roomActivityLines(Self.room, .set([.joinsAndLeaves: .alwaysHide])))
        let second = try KeyedDocumentEdit(.roomActivityLines(Self.room, .set([.pins: .alwaysShow])))

        // Act
        guard case .write(.content(let afterFirst)) = SharedDocumentMerge.merge(first, onto: .absent, policy: .waitForUser),
            case .write(.content(let afterSecond)) = SharedDocumentMerge.merge(second, onto: .present(afterFirst), policy: .waitForUser)
        else {
            Issue.record("a merge wrote nothing")
            return
        }

        // Assert
        #expect(SharedDocumentMerge.isEffectPresent(first, in: .present(afterSecond)))
        #expect(SharedDocumentMerge.isEffectPresent(second, in: .present(afterSecond)))
    }

    /// A document a newer build wrote (`v` above 1) is never written: the edit fails its precondition, and the read
    /// shows every kind at its default with the rows read-only.
    @Test func newerVersionIsNeverWrittenAndReadsAsDefault() throws {
        // Arrange
        let edit = try KeyedDocumentEdit(.activityLines(.set(.joinsAndLeaves, .hide)))
        let newer = try Self.object(#"{"v":2,"kinds":{"joins_and_leaves":"hide"}}"#)

        // Act
        let merged = SharedDocumentMerge.merge(edit, onto: .present(newer), policy: .waitForUser)
        let read = ActivityLineChoices.values(of: .present(newer), as: ActivityLineSetting.self)

        // Assert
        #expect(merged == .preconditionFailed(.present(newer)))
        #expect(read.values.isEmpty)
        #expect(read.origin == .newerVersion)
    }

    /// A `kinds` that is not an object waits for the user; "replace this entry" writes the document afresh with the
    /// edit's kinds. A document already holding the choice needs no write.
    @Test func undecodableKindsWaitAndReplaceWritesAfresh() throws {
        // Arrange
        let edit = try KeyedDocumentEdit(.activityLines(.set(.pins, .hide)))
        let broken = try Self.object(#"{"v":1,"kinds":"pins"}"#)
        let applied = try Self.object(#"{"v":1,"kinds":{"pins":"hide"}}"#)

        // Act
        let waiting = SharedDocumentMerge.merge(edit, onto: .present(broken), policy: .waitForUser)
        let replaced = SharedDocumentMerge.merge(edit, onto: .present(broken), policy: .replace)
        let unchanged = SharedDocumentMerge.merge(edit, onto: .present(applied), policy: .waitForUser)

        // Assert
        #expect(waiting == .needsAttention(edit.key))
        #expect(replaced == .write(.content(applied)))
        #expect(unchanged == .alreadyApplied)
    }

    /// Both edits keep their meaning through the JSON their intents and pending rows store.
    @Test func editsRoundTripTheirStoredJSON() throws {
        // Arrange
        let edits: [SharedDocumentEdit] = [
            .activityLines(.set(.unsupported, .hide)),
            .roomActivityLines(Self.room, .set([.deletedMessages: .alwaysShow, .conversationChanges: ActivityLineOverride?.none])),
        ]

        // Act
        let decoded = try edits.map { try SharedDocumentEdit(json: JSONDocument.parse($0.jsonValue().encoded()).root) }

        // Assert
        #expect(decoded == edits)
    }

    /// A conversation's override wins over Settings in both directions, and a kind it does not override follows
    /// Settings, including a change of Settings made later.
    @Test func overrideWinsBothWaysAndSameAsSettingsFollowsSettings() {
        // Arrange
        let conversation = ConversationActivityLines(overrides: [.joinsAndLeaves: .alwaysShow, .pins: .alwaysHide], origin: .readable)
        let hidingAll = ActivityLineSettings(hidden: Set(ActivityLineKind.allCases), origin: .readable)
        let showingAll = ActivityLineSettings(hidden: [], origin: .readable)

        // Act
        let underHiding = ActivityLineKind.allCases.filter { conversation.shows($0, under: hidingAll) }
        let underShowing = ActivityLineKind.allCases.filter { conversation.shows($0, under: showingAll) }

        // Assert
        #expect(underHiding == [.joinsAndLeaves])
        #expect(underShowing == ActivityLineKind.allCases.filter { $0 != .pins })
        #expect(ActivityLineVisibility(settings: hidingAll, conversation: conversation).hidden == Set(ActivityLineKind.allCases).subtracting([.joinsAndLeaves]))
        #expect(ActivityLineVisibility(settings: showingAll, conversation: conversation).hidden == [.pins])
        #expect(ActivityLineVisibility(settings: showingAll, conversation: .sameAsSettings) == .everything)
    }

    /// Pin changes and deleted messages are hidden until Settings shows them, as Slack draws no line for a pin and removes
    /// a deleted message: an account without a document, or with one that leaves them out, hides only those two, and a
    /// document stating "show" for both shows every kind.
    @Test func pinAndDeletedLinesAreHiddenUntilSettingsShowsThem() throws {
        // Arrange
        let silent = try Self.object(#"{"v":1,"kinds":{"joins_and_leaves":"hide"}}"#)
        let showing = try Self.object(#"{"v":1,"kinds":{"pins":"show","deleted_messages":"show"}}"#)

        // Act
        let standard = ActivityLineSettings.standard
        let leftOut = ActivityLineSettings(stated: ActivityLineChoices.values(of: .present(silent), as: ActivityLineSetting.self).values, origin: .readable)
        let shown = ActivityLineSettings(stated: ActivityLineChoices.values(of: .present(showing), as: ActivityLineSetting.self).values, origin: .readable)

        // Assert
        #expect(standard.hidden == [.pins, .deletedMessages])
        #expect(leftOut.hidden == [.joinsAndLeaves, .pins, .deletedMessages])
        #expect(shown.hidden.isEmpty)
        #expect(ActivityLineVisibility(settings: standard, conversation: .sameAsSettings).hidden == [.pins, .deletedMessages])
    }

    /// Settings' choice shows on this Mac as soon as its edit is queued, before the server has it, and the server's copy
    /// with another kind arriving through sync shows together with it.
    @Test func queuedChoiceShowsAtOnceOverTheSyncedCopy() async throws {
        // Arrange
        let unit = try await ActivityLinesUnit.make()
        try await unit.setGlobal(#"{"v":1,"kinds":{"pins":"hide"}}"#)

        // Act
        let before = try await unit.settings()
        try await unit.enqueue(.activityLines(.set(.joinsAndLeaves, .hide)))
        let after = try await unit.settings()

        // Assert
        #expect(before.hidden == [.pins, .deletedMessages])
        #expect(after.hidden == [.pins, .deletedMessages, .joinsAndLeaves])
        #expect(after.origin == .readable)
    }

    /// Every conversation with choices is read, a pending edit of one included, before the server has it; a
    /// conversation without any is left out (it follows Settings).
    @Test func everyConversationReadsAPendingConversationsChoices() async throws {
        // Arrange
        let unit = try await ActivityLinesUnit.make()

        // Act
        let before = try await unit.everyConversation()
        try await unit.enqueue(.roomActivityLines(Self.room, .set([.pins: .alwaysHide])))
        let after = try await unit.everyConversation()

        // Assert
        #expect(before.isEmpty)
        #expect(after[Self.room]?.overrides == [.pins: .alwaysHide])
        #expect(after.count == 1)
    }

    /// The activity-line edits are written at payload version 2, which first carried them (the pins of every kind are
    /// `EditPayloadVersionTests`); a build that knows only version 1 (an older agent) refuses a version 2 payload, so its
    /// engine holds the edit unread for the build that knows it (backbone 10.3; the engine's rule is
    /// `PayloadVersionTests`), and its importer leaves the command in the inbox.
    @Test func activityEditsTravelAtVersionTwoWhichAnOlderBuildHoldsUnread() throws {
        // Arrange
        let editor = SharedDocumentEditor(account: try UserId("@me:example.org"), accountKey: try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"), sender: MemoryDocumentServer())
        var current = IntentKindRegistry()
        try current.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
        var older = IntentKindRegistry()
        try older.register(SharedDocumentEditKind<OlderUserDocuments>(editor: editor))
        let edit = try KeyedDocumentEdit(.activityLines(.set(.joinsAndLeaves, .hide)))
        let payload = SharedDocumentEditPayload(edit: edit, intent: IntentID.random()).jsonValue().encoded()

        // Act
        let byCurrent = current.decodeFixture(kind: UserDocuments.kindID, version: try PayloadVersion(2), payload: payload)
        let byOlder = older.decodeFixture(kind: UserDocuments.kindID, version: try PayloadVersion(2), payload: payload)

        // Assert
        #expect(SharedDocumentEditPayload(edit: edit, intent: IntentID.random()).writtenPayloadVersion == 2)
        #expect(EditSharedDocumentCommand(edit).writtenPayloadVersion == 2)
        guard case .unknownVersion = byOlder else {
            Issue.record("an older build decoded a version 2 edit: \(byOlder)")
            return
        }
        if case .unknownVersion = byCurrent {
            Issue.record("this build refused its own version 2 edit")
        }
    }

    /// The object a JSON text holds.
    static func object(_ text: String) throws -> JSONObject {
        try JSONObject(json: JSONDocument.parse(Array(text.utf8)).root)
    }
}

/// The user's documents as a build before activity lines registered them: the same kind at version 1 only.
private enum OlderUserDocuments: SharedDocumentClass {
    /// `sync.sharedDocumentEdit`.
    static var kindID: IntentKindID { UserDocuments.kindID }
    /// `userVisible`.
    static var profile: RetryProfile { .userVisible }
    /// Version 1 only.
    static var payloadVersions: DeclaredPayloadVersions { .firstOnly }
}

/// A fresh account store with the shared-document import, on a manual clock.
private struct ActivityLinesUnit {
    /// The schema.
    let schema: SchemaFixture
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The edits' import.
    let documents: SharedDocumentImport
    /// The commit clocks.
    let time: ManualTimeSource

    /// A fresh unit.
    static func make() async throws -> ActivityLinesUnit {
        let schema = try SchemaFixture.fresh()
        let lease = try await FileLeaseAcquirer(modules: schema.modules, build: BuildIdentity.buildNumber)
            .acquire(schema.store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: schema.store, lease: lease, registry: .empty, sealing: schema.keys, feed: ChangeFeed())
        let editor = SharedDocumentEditor(account: try UserId("@me:example.org"), accountKey: schema.store.account, sender: MemoryDocumentServer())
        var kinds = IntentKindRegistry()
        try kinds.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
        return ActivityLinesUnit(
            schema: schema, writer: writer, readers: try schema.readers(), documents: SharedDocumentImport(kinds: kinds), time: ManualTimeSource())
    }

    /// Settings' choices a fresh snapshot reads.
    func settings() async throws -> ActivityLineSettings {
        try await readers.read { snapshot throws(StoreFailure) in try ActivityLineChoices.settings(in: snapshot) }.value
    }

    /// Every conversation's choices a fresh snapshot reads.
    func everyConversation() async throws -> [RoomId: ConversationActivityLines] {
        try await readers.read { snapshot throws(StoreFailure) in try ActivityLineChoices.everyConversation(in: snapshot) }.value
    }

    /// Writes the global `app.fabric.activity_lines` as a sync head segment does.
    func setGlobal(_ content: String) async throws {
        let text = #"{"type":"app.fabric.activity_lines","content":\#(content)}"#
        let event = Decoded<AccountDataEvent>.decode(from: try JSONDocument.parse(Array(text.utf8)).root)
        try await write { txn throws(StoreFailure) in
            try GlobalAccountData.write([event], creator: IntentCreator(kinds: IntentKindRegistry()), trace: TraceID.random(), in: &txn)
        }
    }

    /// Queues `edit` as the account's own pending edit.
    func enqueue(_ edit: SharedDocumentEdit) async throws {
        let keyed = try KeyedDocumentEdit(edit)
        let documents = documents
        try await write { txn throws(StoreFailure) in
            _ = try documents.enqueue(keyed, intent: NewEditIntent(id: IntentID.random(), source: .internalWork, trace: TraceID.random()), in: &txn)
        }
    }

    /// Runs `body` in one fenced write on the manual clock.
    private func write(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void) async throws {
        let now = time.timeSource.continuousNow
        _ = try await writer.write(.commandImport(TraceID.random()), context: CommitContext(attention: .none, now: now, receivedAt: now), body)
    }
}
