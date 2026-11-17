package import FabricCore
package import FabricStore
package import FabricWork

/// The person's refused edits of their own settings (DC 13.2, C54): failed `sync.sharedDocumentEdit` intents of the
/// account's data, its conversations' sections and its notification rules. A failed edit is the head of its document's
/// serial lane and holds every later edit of the document behind it, so the window says each one and then removes it
/// (`FailedIntentDismissal`): at the control while a pane follows the edit, else as a line in its health footer.
///
/// A room's state documents (who may do what, its pins, its addresses) are not here: they are the person's act in the
/// room, which the room's own forms follow. A document Fabric keeps for itself never stays failed
/// (`SharedDocumentEdit.isFabricsOwn`), nor do EI's documents, which `sync.identityDocumentEdit` writes until they land.
///
/// ```swift
/// for refused in try RefusedDocumentEdits.read(in: snapshot) { ... }   // oldest first
/// ```
package enum RefusedDocumentEdits {
    /// Every refused edit of the person's settings, oldest first.
    package static func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RefusedDocumentEdit] {
        var refused: [RefusedDocumentEdit] = []
        for bytes in try snapshot.query(FailedDocumentEditQuery.all, UserDocuments.kindID.rawValue) {
            guard let intent = try? IntentID(bytes: bytes), case .found(let header) = try IntentRecords.header(of: intent, in: snapshot), header.state == .failed,
                case .found(let payload) = try IntentRecords.payload(of: intent, as: SharedDocumentEditKind<UserDocuments>.self, in: snapshot),
                let setting = RefusedSetting(payload.edit.edit)
            else {
                continue
            }
            let reason: TerminalReason? = if case .known(let known) = header.terminalReason { known } else { nil }
            refused.append(RefusedDocumentEdit(intent: intent, setting: setting, reason: reason))
        }
        return refused
    }
}

/// One refused edit of the person's settings.
nonisolated package struct RefusedDocumentEdit: Sendable, Hashable {
    /// The failed intent, which the window removes once it said so.
    package let intent: IntentID
    /// The setting it changed.
    package let setting: RefusedSetting
    /// The server's refusal as the intent keeps it; nil for a reason this build cannot read.
    package let reason: TerminalReason?

    /// A refused edit of its parts.
    package init(intent: IntentID, setting: RefusedSetting, reason: TerminalReason?) {
        self.intent = intent
        self.setting = setting
        self.reason = reason
    }
}

/// The setting a refused edit changed, as the window names it.
nonisolated package enum RefusedSetting: Sendable, Hashable {
    /// The people the account ignores (`m.ignored_user_list`).
    case blockedPeople
    /// Who may invite the account (`m.invite_permission_config`).
    case invitations
    /// The emoji and sticker packs the account uses everywhere (`m.image_pack.rooms`).
    case emojiAndStickerPacks
    /// A conversation's section in the list: Favourites, Low Priority (`m.tag`).
    case conversationSection(RoomId)
    /// The identity server (`m.identity_server`).
    case identityServer
    /// Settings' activity lines (`app.fabric.activity_lines`).
    case activityLines
    /// A conversation's activity lines.
    case conversationActivityLines(RoomId)
    /// A notification rule (the account's push rules).
    case notifications

    /// The setting `edit` changes; nil for an edit that is not the person's setting (a room's state, a document Fabric
    /// keeps for itself, EI's documents).
    package init?(_ edit: SharedDocumentEdit) {
        switch edit {
        case .ignoredUsers: self = .blockedPeople
        case .invitePermission: self = .invitations
        case .imagePackRooms: self = .emojiAndStickerPacks
        case .roomTags(let room, _): self = .conversationSection(room)
        case .identityServer: self = .identityServer
        case .activityLines: self = .activityLines
        case .roomActivityLines(let room, _): self = .conversationActivityLines(room)
        case .pushRule: self = .notifications
        case .direct, .recentEmoji, .acceptedTerms, .keyBackup, .secretStorageKey, .secret, .defaultKey, .rollbackMarker, .retiredRollbackMarker,
            .powerLevels, .pinnedEvents, .imagePack, .serverACL, .canonicalAlias, .spaceChild, .spaceParent, .topic:
            return nil
        }
    }
}

extension SharedDocumentEdit {
    /// Whether the document is one Fabric writes for itself, never at the person's word: `m.direct` (a direct chat it
    /// created or accepted, or carried to a room's successor), `m.recent_emoji` (each reaction sent) and
    /// `m.accepted_terms` (terms the person accepted in a sheet that already said so). A refusal of one is not the
    /// person's to hear.
    package var isFabricsOwn: Bool {
        switch self {
        case .direct, .recentEmoji, .acceptedTerms: true
        case .ignoredUsers, .invitePermission, .imagePackRooms, .roomTags, .identityServer, .activityLines, .roomActivityLines, .pushRule,
            .keyBackup, .secretStorageKey, .secret, .defaultKey, .rollbackMarker, .retiredRollbackMarker, .powerLevels, .pinnedEvents, .imagePack,
            .serverACL, .canonicalAlias, .spaceChild, .spaceParent, .topic:
            false
        }
    }
}

/// The failed intents of one kind, oldest first.
private enum FailedDocumentEditQuery: StoreQuery {
    /// By kind.
    case all

    /// The kind identifier.
    typealias Bindings = String
    /// The intent ID bytes.
    typealias Row = [UInt8]

    /// The SQL; state 5 is `failed`, served by `intent_runnable` (state, lane, lane_seq).
    var sql: StaticString { "SELECT intent_id FROM intent WHERE state = 5 AND kind = ?1 ORDER BY created_commit, intent_id" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
