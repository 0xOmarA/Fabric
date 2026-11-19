package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// The persisted state of one `sync.sharedDocumentEdit` intent (DC 13.2): the edit, what to do with an entry
/// that does not decode, how many merge rounds another writer has overwritten, and where the edit stands.
///
/// Everything a resumed edit needs is here, so a restart or handover continues from the committed stage: the
/// fetched base for `merge`, the frozen request for `put`, and the overwritten rounds that bound `verify`.
///
/// ```swift
/// let payload = SharedDocumentEditPayload(edit: try KeyedDocumentEdit(.direct(.add(bob, room))), intent: id)
/// ```
package struct SharedDocumentEditPayload: IntentPayload {
    /// The intent's own ID, the key of its `shared_document_pending` row, which the kind deletes when it
    /// settles the intent (a kind is never told the ID of the intent it runs).
    package let intent: IntentID
    /// The edit.
    package let edit: KeyedDocumentEdit
    /// What a merge does with an entry it must change but cannot decode.
    package let policy: UndecodableEntryPolicy
    /// The merge rounds whose writes another writer overwrote.
    package let rounds: MergeRounds
    /// Where the edit stands.
    package let stage: SharedDocumentEditStage

    /// The lowest version that expresses the edit, which the row is written at (`KeyedDocumentEdit.minimumPayloadVersion`).
    package var writtenPayloadVersion: Int64? {
        edit.minimumPayloadVersion
    }

    /// A new edit of intent `intent`: nothing fetched, no round overwritten, undecodable entries wait for the
    /// user.
    package init(edit: KeyedDocumentEdit, intent: IntentID) {
        self.init(intent: intent, edit: edit, policy: .waitForUser, rounds: .none, stage: .unfetched)
    }

    /// A payload from its parts.
    init(intent: IntentID, edit: KeyedDocumentEdit, policy: UndecodableEntryPolicy, rounds: MergeRounds, stage: SharedDocumentEditStage) {
        self.intent = intent
        self.edit = edit
        self.policy = policy
        self.rounds = rounds
        self.stage = stage
    }

    /// Decodes `{intent, edit, policy, rounds, stage}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        self.init(
            intent: try IntentIDText.decode(json.member("intent")), edit: try json.decode(KeyedDocumentEdit.self, at: "edit"), policy: try json.decode(UndecodableEntryPolicy.self, at: "policy"),
            rounds: try json.decode(MergeRounds.self, at: "rounds"), stage: try json.decode(SharedDocumentEditStage.self, at: "stage"))
    }

    /// Encodes `{intent, edit, policy, rounds, stage}`.
    package func jsonValue() -> JSONValue {
        ["intent": .string(intent.description), "edit": edit.jsonValue(), "policy": policy.jsonValue(), "rounds": rounds.jsonValue(), "stage": stage.jsonValue()]
    }

    /// The same edit at another stage.
    func at(_ stage: SharedDocumentEditStage) -> SharedDocumentEditPayload {
        SharedDocumentEditPayload(intent: intent, edit: edit, policy: policy, rounds: rounds, stage: stage)
    }

    /// The same edit after another overwritten round.
    func overwritten(_ rounds: MergeRounds, base: LatestDocument) -> SharedDocumentEditPayload {
        SharedDocumentEditPayload(intent: intent, edit: edit, policy: policy, rounds: rounds, stage: .fetched(base))
    }

    /// The user chose "replace this entry" (DC 13.2): the next merge overwrites the undecodable entry, against
    /// a copy fetched again, never the one the park was decided on.
    func replacingUndecodableEntry() -> SharedDocumentEditPayload {
        SharedDocumentEditPayload(intent: intent, edit: edit, policy: .replace, rounds: rounds, stage: .unfetched)
    }
}

/// Where a shared-document edit stands between its steps (DC 13.2).
package enum SharedDocumentEditStage: Sendable, Hashable, JSONCodable {
    /// No copy fetched yet, or the last one may be stale: `fetchLatest` comes next.
    case unfetched
    /// The latest copy `merge` applies the patch to.
    case fetched(LatestDocument)
    /// The exact request `put` sends once, and that `verify` checks the effect of.
    case frozen(SharedDocumentWrite)

    /// Decodes `["unfetched"]`, `["fetched", latest]` or `["frozen", write]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "editStage")
        switch (tagged.tag, tagged.parts.count) {
        case ("unfetched", 0): self = .unfetched
        case ("fetched", 1): self = .fetched(try LatestDocument(json: tagged.parts[0]))
        case ("frozen", 1): self = .frozen(try SharedDocumentWrite(json: tagged.parts[0]))
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .unfetched: ["unfetched"]
        case .fetched(let latest): ["fetched", latest.jsonValue()]
        case .frozen(let write): ["frozen", write.jsonValue()]
        }
    }
}

/// How many of an edit's merge rounds another writer overwrote between its `put` and its `verify`: at most
/// `limit`, after which the edit fails with `concurrentEditing` for the user to decide (DC 13.2).
package struct MergeRounds: Sendable, Hashable, JSONCodable {
    /// No round overwritten yet.
    package static let none = MergeRounds(validated: 0)
    /// The overwritten rounds after which the edit stops.
    static let limit = 5

    /// The rounds overwritten so far, from 0 to `limit - 1`.
    package let overwritten: Int

    /// Wraps a count known to be in range.
    private init(validated overwritten: Int) {
        self.overwritten = overwritten
    }

    /// Decodes a count from 0 to `limit - 1`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let count = try json.int64()
        guard count >= 0, count < Int64(Self.limit) else {
            throw TaggedJSON.violation("mergeRounds")
        }
        self.init(validated: Int(count))
    }

    /// Encodes the count.
    package func jsonValue() -> JSONValue {
        .number(JSONNumber(Int64(overwritten)))
    }

    /// What one more overwritten round leaves.
    func afterOverwrite() -> RoundOutcome {
        let next = overwritten + 1
        return next < Self.limit ? .another(MergeRounds(validated: next)) : .exhausted
    }
}

/// What an overwritten round leaves of an edit's merge rounds.
enum RoundOutcome: Sendable, Equatable {
    /// Merge again; this many rounds have been overwritten.
    case another(MergeRounds)
    /// Every round was overwritten.
    case exhausted
}

/// The steps of `sync.sharedDocumentEdit`, DC 13.2's four rows.
package enum SharedDocumentStep: String, IntentStep {
    /// `GET` the document; a 404 is a confirmed absence.
    case fetchLatest
    /// Apply the patch to the fetched copy and freeze the exact request.
    case merge
    /// Send the frozen request once.
    case put
    /// `GET` again and decide by the patch's effect.
    case verify
}

/// The responses of the remote steps.
package enum SharedDocumentResponse: Sendable, Equatable {
    /// `fetchLatest` and `verify` read this copy.
    case latest(LatestDocument)
    /// `put` was answered with a success.
    case written
}

/// Which retry profile a document's edits run under (DC 12.1): user-visible settings, or EI's documents,
/// which must succeed.
///
/// Each class is its own registration of `SharedDocumentEditKind`, because a kind's profile is static.
package protocol SharedDocumentClass: Sendable {
    /// The kind identifier of the class's registration.
    static var kindID: IntentKindID { get }
    /// The retry profile.
    static var profile: RetryProfile { get }
    /// The payload versions the class's kind writes and reads (backbone 4.2): a version whose edits an older build
    /// cannot decode is a new version, so such a build holds the intent unread instead of failing it.
    static var payloadVersions: DeclaredPayloadVersions { get }
}

/// Account data, tags, ignore lists, power levels, space children, push rules and the other documents the user
/// edits in settings: `sync.sharedDocumentEdit`, `userVisible`.
package enum UserDocuments: SharedDocumentClass {
    /// `sync.sharedDocumentEdit`.
    package static var kindID: IntentKindID { IntentKindID("sync.sharedDocumentEdit") }
    /// `userVisible`.
    package static var profile: RetryProfile { .userVisible }
    /// Version 2 adds the `activityLines` and `roomActivityLines` edits (DESIGN 3.8.8.6), version 3 an image's
    /// description (`ImagePackPatch.describeImage`); earlier versions' payloads decode unchanged, and each row is written
    /// at the lowest version that expresses its edit (`SharedDocumentEditPayload.writtenPayloadVersion`).
    package static var payloadVersions: DeclaredPayloadVersions { DeclaredPayloadVersions(oldestReadable: 1, current: 3) }
}

/// EI's documents (secret storage, secrets, `m.key_backup`, the rollback marker), whose edits must eventually
/// succeed: `sync.identityDocumentEdit`, `mustSucceed`.
package enum IdentityDocuments: SharedDocumentClass {
    /// `sync.identityDocumentEdit`.
    package static var kindID: IntentKindID { IntentKindID("sync.identityDocumentEdit") }
    /// `mustSucceed`.
    package static var profile: RetryProfile { .mustSucceed }
    /// EI's documents have had one encoding.
    package static var payloadVersions: DeclaredPayloadVersions { .firstOnly }
}

/// Which class an edit's document belongs to.
package enum DocumentEditClass: Sendable, Hashable {
    /// `UserDocuments`.
    case user
    /// `IdentityDocuments`.
    case identity
}

/// The class of each edit.
extension SharedDocumentEdit {
    /// EI's documents are `identity`; every other document is `user`.
    package var documentClass: DocumentEditClass {
        switch self {
        case .keyBackup, .secretStorageKey, .secret, .defaultKey, .rollbackMarker, .retiredRollbackMarker:
            .identity
        case .direct, .ignoredUsers, .recentEmoji, .invitePermission, .imagePackRooms, .powerLevels, .pinnedEvents, .imagePack, .serverACL, .canonicalAlias,
            .spaceChild, .spaceParent, .topic, .pushRule, .roomTags, .identityServer, .acceptedTerms, .activityLines, .roomActivityLines:
            .user
        }
    }
}

/// Intent IDs as the 32 lower-case hex digits of their `description`, the form payloads and commands store
/// them in.
enum IntentIDText {
    /// Decodes 32 hex digits.
    static func decode(_ json: JSONView) throws(JSONDecodingError) -> IntentID {
        let digits = Array(try json.string().utf8)
        let bytes = stride(from: 0, to: digits.count, by: 2).compactMap { offset -> UInt8? in
            guard offset + 1 < digits.count, let high = value(of: digits[offset]), let low = value(of: digits[offset + 1]) else {
                return nil
            }
            return high << 4 | low
        }
        guard bytes.count * 2 == digits.count else {
            throw TaggedJSON.violation("intentID")
        }
        do {
            return try IntentID(bytes: bytes)
        } catch {
            throw TaggedJSON.violation("intentID")
        }
    }

    /// The value of one lower-case hex digit.
    private static func value(of digit: UInt8) -> UInt8? {
        switch digit {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): digit - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): digit - UInt8(ascii: "a") + 10
        default: nil
        }
    }
}
