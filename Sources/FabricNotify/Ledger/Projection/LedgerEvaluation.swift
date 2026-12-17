internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
internal import FabricPush
internal import FabricStore
internal import FabricSync

/// One stored event as the ledger evaluates it (PN 1.7.4 step 4): the decrypted clear event when the plaintext
/// source has it, otherwise the `m.room.encrypted` envelope, classified by FabricPush's `Notability` with the same
/// rules, context and ignored list as DC's counts, so the count and the notification of an event come from one
/// evaluation (PN-D8).
struct LedgerEvaluation {
    /// How the event was read.
    let form: PushableForm
    let push: PushDecision
    /// What the ledger does with the event beyond its push decision.
    let role: EventRole
    /// The effective event type (the decrypted type for decrypted events).
    let type: String
    /// The event's content as evaluated (clear or decrypted), for previews.
    let content: JSONView?

    /// Evaluates `event` of `room` (`roomId`), or `nil` when its stored bytes do not parse.
    static func evaluate(
        _ event: StoredEvent, roomId: RoomId, sender: UserId, account: AccountPushFacts, roomFacts: RoomPushFacts,
        plaintext: any EventPlaintextSource, ownUser: UserId, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> LedgerEvaluation? {
        guard let envelope = event.envelope,
            let read = try PushableEvent.read(event.nid, type: event.type, envelope: envelope.root, room: roomId, plaintext: plaintext, in: txn)
        else { return nil }
        let type = read.decryptedType ?? event.type
        let state: EventRedactionState = event.redaction == .redacted ? .redacted : .intact
        let notability = Notability.classify(
            read, state: state, rules: account.rules, context: roomFacts.context(sender: sender), ignored: account.ignored)
        let role = Self.role(type: type, content: read.content, ownUser: ownUser, serverNotices: roomFacts.serverNotices)
        return LedgerEvaluation(form: read.form, push: notability.push, role: role, type: type, content: read.content)
    }

    /// The decision the presentation uses: a determined decision as it is, an undetermined one by its provisional
    /// decision (only after the context grace, or at a final segment, PN 1.7.6); none for an ignored server
    /// notice, whatever the rules say.
    var provisionalPresentation: NotifyPresentation? {
        guard role != .ignoredServerNotice else {
            return nil
        }
        switch push {
        case .notify(let presentation), .undetermined(_, .notify(let presentation)): return presentation
        case .silent, .undetermined(_, .silent): return nil
        }
    }

    /// Whether the decision is undetermined; an ignored server notice never waits for context.
    var isUndetermined: Bool {
        if case .undetermined = push, role != .ignoredServerNotice {
            return true
        }
        return false
    }

    /// The ledger's role for an event of `type` with `content` in a room with `serverNotices`.
    private static func role(type: String, content: JSONView?, ownUser: UserId, serverNotices: ServerNoticeRoom) -> EventRole {
        if serverNotices.ignores(type: type, content: content) {
            return .ignoredServerNotice
        }
        switch type {
        case "m.call.invite":
            return .callInvite
        case "m.room.message":
            guard (try? content?.member("msgtype").string()) == "m.key.verification.request",
                let to = try? content?.decode(UserId.self, at: "to")
            else {
                return .message
            }
            return to == ownUser ? .verificationRequestToUser : .message
        case "m.rtc.notification", "org.matrix.msc4075.rtc.notification", "org.matrix.msc4075.call.notify":
            return .unsupportedCall
        default:
            return .message
        }
    }
}

/// What the ledger does with an event beyond its push decision.
enum EventRole: Sendable, Equatable {
    /// An ordinary event: its decision presents it as a message.
    case message
    /// An `m.call.invite`: the ring decider decides (PN 1.9).
    case callInvite
    /// An in-room verification request addressed to the user: its alert is the one notification
    /// (`suppressed(.representedByAlert)`, PN 1.7.3).
    case verificationRequestToUser
    /// A MatrixRTC notification: at most an `unsupportedCall` notification, never a ring (PN 1.9).
    case unsupportedCall
    /// An `m.server_notice` message outside the server-notices room: ignored, never presented
    /// (`suppressed(.serverNoticeOutsideNoticeRoom)`, DC 9.9).
    case ignoredServerNotice
}

/// An event's clamped age at receipt, read from its stored bytes (`unsigned.age`, backbone 3.7).
enum StoredAge {
    /// The age of `event` as received with `window`.
    static func of(_ event: StoredEvent, window: ObservationWindow) -> Knowledge<EventAge> {
        let reported = ((try? event.envelope?.root["unsigned"]?.member("age").int64()) ?? nil).map(WireNumber.integer)
        return EventAge.atReceipt(reportedMilliseconds: reported, window: window)
    }

    /// The milliseconds of a known age, for `notify_candidate.age_ms`.
    static func milliseconds(_ age: Knowledge<EventAge>) -> Int64? {
        guard case .known(let known) = age else {
            return nil
        }
        let components = known.duration.components
        return components.seconds &* 1_000 &+ components.attoseconds / 1_000_000_000_000_000
    }
}

/// DC's classification of an own `m.room.member` join event placed in main (PN 5.1 `OwnJoinKind`, DC 9.1): from
/// `unsigned.prev_content.membership`, else the replaced own member event the store holds, else the own member event
/// placed right before it with no gap between (`AdjacentOwnMember`), else the own member event of its batch's legacy
/// state block (`BatchStartOwnMember`), which classify a join on a server that sends neither unsigned field (the
/// sweep's `spec-minimum` profile, PN-S47, PN-S52).
enum OwnJoinClassifier {
    /// The kind of `event` when it is the user's own membership event with membership `join`; `nil` otherwise.
    static func kind(of event: StoredEvent, ownUser: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> OwnJoin? {
        guard event.type == "m.room.member", event.stateKey.map({ $0.utf8.elementsEqual(ownUser.rawValue.utf8) }) == true,
            let root = event.envelope?.root, (try? root.member("content").member("membership").string()) == "join"
        else {
            return nil
        }
        let unsigned = root["unsigned"]
        if let previous = unsigned?["prev_content"] {
            return (try? previous.member("membership").string()) == "join" ? .profileChange : .transition
        }
        if let replaced = (try? unsigned?["replaces_state"]?.string()).flatMap({ try? EventId($0) }),
            case .interned(let reference) = try txn.lookup(replaced), let stored = try EventReads.event(reference.nid, in: txn),
            let previous = try? stored.envelope?.root.member("content").member("membership").string()
        {
            return previous == "join" ? .profileChange : .transition
        }
        let adjacent = try AdjacentOwnMember.before(event.nid, room: event.room, account: ownUser, in: txn)
        let previous: AdjacentOwnMemberLookup
        switch adjacent {
        case .found: previous = adjacent
        case .unknown: previous = try BatchStartOwnMember.of(event.nid, room: event.room, account: ownUser, in: txn)
        }
        switch previous {
        case .found(_, let raw):
            guard let membership = try? JSONDocument.parse(raw).root.member("content").member("membership").string() else {
                return .unclassified
            }
            return membership == "join" ? .profileChange : .transition
        case .unknown:
            return .unclassified
        }
    }
}

/// What an own join event placed in main is (PN 5.1 `OwnJoinKind`).
enum OwnJoin: Sendable, Equatable {
    case transition
    /// A profile change while joined.
    case profileChange
    /// Not decidable from the store.
    case unclassified
}
