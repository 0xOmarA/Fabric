internal import FabricCore
internal import FabricStore

/// The `notifications` category's account of every notification Fabric posts, does not post and takes away
/// (requirement 8; backbone 7.1, 7.2), so a notification that never appeared can be explained after the fact from the
/// unified log alone.
///
/// A line carries only what is safe to keep: the notification's identifier and the room and event it is about, each
/// hash-masked (correlatable, never readable), and enum case names (the subject's kind, how it sounds and interrupts,
/// its relevance, the suppression or withdrawal reason) and the process that posted. Never a name, a room name or the
/// text: none of those reaches these functions.
///
/// Levels follow backbone 7.1, which keeps per-event lines from flooding the persisted log:
///
/// | Line | Level |
/// |------|-------|
/// | posted, posted again in place, removed, dismissed by the user, rejected, already delivered | `notice` (each bounded by what the system shows: at most 64 adds a pass) |
/// | a live event's notification withdrawn | `notice` |
/// | a live event not notified because the room was in view, it was read elsewhere first, it was redacted first, the user left or ignored the sender, or an alert stands for it | `notice` |
/// | a live event not notified because the rules are silent (muted room, mentions-only room, not a message that notifies), "Notifications on this Mac" is off, or it was paged into an open room | `info` (one per message in a busy muted room) |
/// | everything about catch-up arrivals, too old, never decrypted | `debug` (a backlog of thousands writes no persisted line per event) |
enum NotificationLog {
    /// The presenter accepted `add` from the poster of `role`.
    static func posted(_ add: OpenedAdd, by role: ProcessRole, under prefix: String) {
        let identifier = add.revision.identifier.rawValue
        let revision = add.revision.revision
        let kind = subjectKind(of: add.revision.identifier, under: prefix)
        let sound = add.sound.rawValue
        let interruption = add.interruption.rawValue
        let relevance = add.request.relevance.rawValue
        Log.notifications.notice(
            "notification posted by the \(role.rawValue, privacy: .public) process: \(kind, privacy: .public) \(identifier, privacy: .private(mask: .hash)) revision \(revision, privacy: .public), sound \(sound, privacy: .public), \(interruption, privacy: .public), relevance \(relevance, privacy: .public)"
        )
    }

    /// A pending first present the delivered list already held (added before a crash): recorded, not posted twice.
    static func alreadyDelivered(_ revision: PresentedRevision, by role: ProcessRole, under prefix: String) {
        let identifier = revision.identifier.rawValue
        let kind = subjectKind(of: revision.identifier, under: prefix)
        Log.notifications.notice(
            "notification not posted again by the \(role.rawValue, privacy: .public) process: \(kind, privacy: .public) \(identifier, privacy: .private(mask: .hash)) is already delivered"
        )
    }

    /// The poster of `role` removed `identifier` from the delivered notifications: the store no longer lists it as
    /// live (withdrawn, a crash's leftover, another store's).
    static func removed(_ identifier: NotificationIdentifier, by role: ProcessRole, under prefix: String) {
        let kind = subjectKind(of: identifier, under: prefix)
        Log.notifications.notice(
            "notification removed by the \(role.rawValue, privacy: .public) process: \(kind, privacy: .public) \(identifier.rawValue, privacy: .private(mask: .hash))"
        )
    }

    /// The user removed `identifier` from Notification Center; it is never shown again.
    static func dismissed(_ identifier: NotificationIdentifier, by role: ProcessRole, under prefix: String) {
        let kind = subjectKind(of: identifier, under: prefix)
        Log.notifications.notice(
            "notification dismissed by the user, seen by the \(role.rawValue, privacy: .public) process: \(kind, privacy: .public) \(identifier.rawValue, privacy: .private(mask: .hash))"
        )
    }

    /// A notification that will not be posted: posting was not allowed for 120 s, or the presenter refused it.
    static func rejected(_ rejection: PresentedRejection, by role: ProcessRole, under prefix: String) {
        let kind = subjectKind(of: rejection.identifier, under: prefix)
        let reason = String(describing: rejection.reason)
        Log.notifications.notice(
            "notification not posted by the \(role.rawValue, privacy: .public) process: \(kind, privacy: .public) \(rejection.identifier.rawValue, privacy: .private(mask: .hash)), \(reason, privacy: .public)"
        )
    }

    /// The ledger wrote `row` of the room `roomId`: a line when its state is terminal (never shown, or taken back). It
    /// runs once per candidate inside the sync batch's transaction, so nothing is rendered unless the level is enabled.
    static func decided(_ row: CandidateRow, roomId: RoomId) {
        switch row.state {
        case .suppressed(let reason):
            Log.notifications.log(
                level(of: reason, arrival: row.arrival),
                "notification not shown: \(String(describing: reason), privacy: .public), \(String(describing: row.arrival), privacy: .public) \(String(describing: row.source), privacy: .public) in room \(roomId.rawValue, privacy: .private(mask: .hash)), subject \(String(row.subject), privacy: .private(mask: .hash))"
            )
        case .withdrawn(let reason):
            Log.notifications.log(
                level(ofWithdrawalOf: row.arrival),
                "notification withdrawn: \(String(describing: reason), privacy: .public), \(String(describing: row.arrival), privacy: .public) \(String(describing: row.source), privacy: .public) in room \(roomId.rawValue, privacy: .private(mask: .hash)), subject \(String(row.subject), privacy: .private(mask: .hash))"
            )
        case .awaitingDecryption, .awaitingContext, .pendingCatchUp, .placeholderShown, .shown, .summarised:
            break
        }
    }

    /// The level of a withdrawal: `notice` for a live arrival, `debug` for a catch-up one.
    static func level(ofWithdrawalOf arrival: ArrivalClass) -> LogLevel {
        switch arrival {
        case .live: .notice
        case .catchUp: .debug
        }
    }

    /// The level of a suppression (the table above).
    static func level(of reason: SuppressionReason, arrival: ArrivalClass) -> LogLevel {
        guard case .live = arrival else {
            return .debug
        }
        switch reason {
        case .focused, .readBeforeShown, .redactedBeforeShown, .notApplicable, .representedByAlert:
            return .notice
        case .silentByRules, .silentAfterDecryption, .serverNoticeOutsideNoticeRoom, .deviceDeliveryOff, .viewedInTimeline:
            return .info
        case .tooOld, .expiredUndecrypted, .missedWhileIgnored:
            return .debug
        }
    }

    /// The kind of the subject `identifier` names, by its case name; `other` for an identifier the ledger did not write.
    private static func subjectKind(of identifier: NotificationIdentifier, under prefix: String) -> String {
        switch PresentedKey(identifier, under: prefix) {
        case .ledger(let key): String(describing: key.kind)
        case .verbatim: "other"
        }
    }
}

/// A channel's level chosen at the call, for lines whose level depends on what they report.
extension LogChannel {
    /// Logs `message` at `level`.
    func log(_ level: LogLevel, _ message: LogMessage) {
        switch level {
        case .debug: debug(message)
        case .info: info(message)
        case .notice: notice(message)
        case .error: error(message)
        case .fault: fault(message)
        }
    }
}
