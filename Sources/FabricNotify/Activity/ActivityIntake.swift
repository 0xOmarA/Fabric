internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
internal import FabricPush
internal import FabricRichText
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// The inbox's projection over the same committed timeline facts as the notification ledger. No desktop
/// delivery decision, presentation policy or agent-access grant determines whether a source enters Activity.
struct ActivityIntake {
    let configuration: LedgerConfiguration
    let account: AccountPushFacts
    let own: UserNid

    /// Ingest after the earlier stages have resolved edits, relations, membership and receipts.
    static func apply(
        configuration: LedgerConfiguration, account: AccountPushFacts, dirty: DirtySet, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let relevant: Set<InputKind> = [.timeline, .relations, .redactions, .decryption, .receipts, .membership, .accountData]
        let marks = dirty.restricted(to: relevant, .everything)
        guard !marks.isEmpty else { return }
        let own = try txn.intern(configuration.account)
        let intake = Self(configuration: configuration, account: account, own: own)
        if marks.scopes(of: .accountData).contains(.account) {
            for ignored in account.ignoredNids {
                try txn.execute(ActivityWithdraw.ignored, ignored.value, effect: .changes([.activityInbox: [.account]]))
            }
        }
        var eventsByRoom: [RoomId: Set<EventId>] = [:]
        var rooms: Set<RoomId> = []
        for (kind, scopes) in marks.marks {
            for scope in scopes {
                guard case .inside(let room) = scope.room else { continue }
                rooms.insert(room)
                if kind != .receipts && kind != .accountData, case .event(_, let event) = scope {
                    eventsByRoom[room, default: []].insert(event)
                }
            }
        }
        for roomID in rooms.sorted(by: { $0.rawValue < $1.rawValue }) {
            let receiptsChanged = !marks.restricted(to: [.receipts], .room(roomID)).isEmpty
            let membershipChanged = !marks.restricted(to: [.membership], .room(roomID)).isEmpty
            try intake.ingest(roomID, events: eventsByRoom[roomID] ?? [], receiptsChanged: receiptsChanged,
                              membershipChanged: membershipChanged, in: &txn)
        }
    }

    private func ingest(
        _ roomID: RoomId, events: Set<EventId>, receiptsChanged: Bool, membershipChanged: Bool, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard case .interned(let room) = try txn.lookup(roomID), let meta = try TimelineReads.meta(of: room, in: txn) else { return }
        let effect = StatementEffect.changes([.activityInbox: [.room(roomID)]])
        if meta.membership == .invited {
            try invite(room: room, roomID: roomID, epoch: meta.membershipEpoch, effect: effect, in: &txn)
        }
        if membershipChanged {
            if meta.membership == .joined, meta.membershipEpoch > 0 {
                try settleInvite(.joined, room: room, epoch: meta.membershipEpoch - 1, effect: effect, in: &txn)
            } else if meta.membership == .left,
                try declinedInvite(room: room, roomID: roomID, epoch: meta.membershipEpoch, in: txn)
            {
                try settleInvite(.declined, room: room, epoch: meta.membershipEpoch, effect: effect, in: &txn)
            }
        }
        guard meta.membership == .joined else {
            if meta.membership != .invited {
                try txn.execute(ActivityWithdraw.room, room.value, effect: effect)
            }
            return
        }
        if receiptsChanged {
            try txn.execute(ActivityReceiptAdvance(), Parameters(room, own), effectIfMatched: effect)
        }
        guard !events.isEmpty else { return }
        let facts = try RoomPushFacts.read(room: room, account: configuration.account, own: own, in: txn)
        let direct = try EventReads.isDirect(room: room, in: txn)
        let interest = try txn.query(ActivityRoomInterestRead(), room).first
        let setting = NotificationSettingsEditor.roomSetting(of: roomID, rules: account.rules)
        let context = ActivityIntakeRoom(id: roomID, nid: room, epoch: meta.membershipEpoch, facts: facts, direct: direct, interest: interest, setting: setting)
        let dirtyPosts = try resolve(events, in: &txn)
        for post in dirtyPosts.posts {
            try observe(post, context: context, effect: effect, in: &txn)
        }
        for target in dirtyPosts.reactionTargets {
            try reactions(to: target, context: context, effect: effect, in: &txn)
        }
    }

    private func resolve(_ events: Set<EventId>, in txn: inout WriteTransaction) throws(StoreFailure)
        -> (posts: [ActivityStoredPost], reactionTargets: Set<EventNid>)
    {
        var seen: Set<EventNid> = []
        var posts: [ActivityStoredPost] = []
        var targets: Set<EventNid> = []
        for id in events {
            guard case .interned(let reference) = try txn.lookup(id) else { continue }
            let event = reference.nid
            let relation = try txn.query(LedgerEventSQL.relation, event).first
            if relation?.type == .annotation {
                if let relation { targets.insert(relation.target) }
                // The addition's withdrawn row also needs removal on redaction or validity changes.
                if relation?.validity != .valid, case .interned(let room) = try txn.identifier(of: reference.container) {
                    try txn.execute(ActivityWithdraw.event, event.value, effect: .changes([.activityInbox: [.room(room)]]))
                }
                continue
            }
            let canonical = relation?.type == .replace ? relation?.target ?? event : event
            guard seen.insert(canonical).inserted,
                let stored = try EventReads.event(canonical, in: txn),
                let place = try TimelineReads.placement(of: canonical, in: txn)
            else { continue }
            posts.append(ActivityStoredPost(event: stored, placement: place))
            if stored.sender == own { targets.insert(canonical) }
        }
        posts.sort { OrderBytes.precedes($0.placement.key, $1.placement.key) }
        return (posts, targets)
    }

    private func observe(_ post: ActivityStoredPost, context: ActivityIntakeRoom, effect: StatementEffect, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let stored = post.event
        if stored.redaction == .redacted || account.ignoredNids.contains(stored.sender) {
            try txn.execute(ActivityWithdraw.event, stored.nid.value, effect: effect)
            return
        }
        guard stored.stateKey == nil, stored.room == context.nid, try wasJoined(post.placement, in: context, txn: txn),
            case .interned(let sender) = try txn.identifier(of: stored.sender),
            case .interned(let id) = try txn.identifier(of: stored.nid)
        else { return }
        let thread = try txn.query(LedgerEventSQL.thread, stored.nid).first
        guard thread?.kind != .unresolved else { return }
        let root = thread?.root
        if stored.sender == own {
            if let root, post.placement.role == .main, try readablePost(stored, room: context.id, in: txn) != nil {
                try txn.execute(ActivityParticipationWrite(), Parameters(context.nid, root, post.placement.key), effect: .bookkeeping)
            }
            return
        }
        let edit = try EventReads.latestEdit(of: stored.nid, in: txn)
        let contentEvent = try edit.flatMap { event throws(StoreFailure) in try EventReads.event(event, in: txn) } ?? stored
        guard let read = try readablePost(contentEvent, room: context.id, in: txn), let content = read.content else { return }
        let payload = content["m.new_content"] ?? content
        let addressed = mentions(in: edit == nil ? content : payload, sender: sender, context: context, original: edit == nil ? read : nil)
        let rootEvent = try root.flatMap { event throws(StoreFailure) in try EventReads.event(event, in: txn) }
        let state = try root.flatMap { event throws(StoreFailure) in try txn.query(ActivityThreadRead(), Parameters(context.nid, event)).first }
        var source = ActivityPost()
        if context.direct { source.conversation = context.facts.roomSize == .twoMembers ? .direct : .groupDirect }
        source.inThread = root != nil
        source.wroteRoot = rootEvent?.sender == own
        source.follow = state?.follow ?? .inherit
        source.participated = state?.participation.map { !OrderBytes.precedes(post.placement.key, $0) } ?? false
        source.followEveryThread = context.interest?.everyThread ?? false
        let messageType = try? payload["msgtype"]?.string()
        source.fromConfiguredApp = messageType == "m.notice" || messageType == "m.server_notice"
        source.addressed = addressed
        source.delivery = context.delivery
        source.enrolledRoom = context.interest?.allPosts ?? (context.setting == .allMessages)
        let trigger = try edit.flatMap { event throws(StoreFailure) in try TimelineReads.placement(of: event, in: txn) } ?? post.placement
        if trigger.role == .main, addressed.contains(.personalMention) {
            try txn.execute(ActivityParticipationWrite(), Parameters(context.nid, root ?? stored.nid, trigger.key), effect: .bookkeeping)
        }
        let reasons = source.reasons
        guard !reasons.isEmpty else {
            if edit != nil { try txn.execute(ActivityWithdraw.event, stored.nid.value, effect: effect) }
            return
        }
        let key = trigger.role == .main ? trigger.key : nil
        let receipt = try key.flatMap { _ throws(StoreFailure) in
            try txn.query(ActivityReceiptRead(), Parameters(context.nid, own, root?.value ?? -1)).first
        }
        let time = stored.originTimestamp.milliseconds
        let unread = try Self.observedArrival(of: edit ?? stored.nid, room: context.nid, in: txn)
        let group = try groupKey(id: id, root: root, in: context, direct: reasons.contains(.direct), time: time, txn: txn)
        try txn.execute(
            ActivityOccurrenceWrite(),
            Parameters(id.rawValue, context.nid, stored.nid as EventNid?, stored.nid as EventNid?, stored.sender as UserNid?, root,
                       reasons.rawValue, time, group, context.epoch, key, receipt, nil as String?, unread && key != nil ? 1 : 0),
            effect: effect)
    }

    private func reactions(to target: EventNid, context: ActivityIntakeRoom, effect: StatementEffect, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard let source = try EventReads.event(target, in: txn), source.room == context.nid, source.sender == own, source.redaction != .redacted,
            let placement = try TimelineReads.placement(of: target, in: txn), try wasJoined(placement, in: context, txn: txn)
        else { return }
        let root = try EventReads.threadRoot(of: target, in: txn)
        for reaction in try txn.query(ActivityReactionRead(), target) {
            guard let event = try EventReads.event(reaction.event, in: txn), event.sender != own, !account.ignoredNids.contains(event.sender),
                case .interned(let id) = try txn.identifier(of: reaction.event)
            else { continue }
            try txn.execute(
                ActivityOccurrenceWrite(),
                Parameters(id.rawValue, context.nid, reaction.event as EventNid?, target as EventNid?, event.sender as UserNid?, root,
                           ActivityReasons.reaction.rawValue, event.originTimestamp.milliseconds, id.rawValue, context.epoch,
                           nil as [UInt8]?, nil as [UInt8]?, reaction.key as String?, 0),
                effect: effect)
        }
    }

    private func invite(room: RoomNid, roomID: RoomId, epoch: Int64, effect: StatementEffect, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let invitation = try txn.query(inviteRowQuery, room).first, case .shown = try InviteVisibility.of(inviter: invitation.inviter, in: txn) else { return }
        let key = "invite/\(roomID.rawValue)/\(epoch)"
        let time: Int64
        if case .known(let now) = configuration.homeserverClock.now { time = now.milliseconds } else { time = 0 }
        try txn.execute(
            ActivityOccurrenceWrite(),
            Parameters(key, room, nil as EventNid?, nil as EventNid?, invitation.inviter, nil as EventNid?,
                       ActivityReasons.invitation.rawValue, time, key, epoch, nil as [UInt8]?, nil as [UInt8]?, nil as String?, 1),
            effect: effect)
    }

    /// A confirmed own leave command, or a newer own authored leave state event, proves decline rather than revocation.
    private func declinedInvite(room: RoomNid, roomID: RoomId, epoch: Int64, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard let first = try txn.query(ActivityInviteSQL.pendingByEpoch, Parameters(room, epoch, ActivityReasons.invitation.rawValue)).first else {
            return false
        }
        if case .intent(let intent, _) = txn.origin,
            case .found(let payload) = try IntentRecords.payload(of: intent, as: MembershipKind.self, in: txn),
            payload.room == roomID, case .leave = payload.action
        { return true }
        let source = try txn.query(ActivityInviteSQL.leaveAfterInvite, Parameters(room, configuration.account.rawValue, own, first)).first
        guard let source, let event = try? JSONDocument.parse(source) else { return false }
        return (try? event.root["content"]?.member("membership").string()) == "leave"
    }

    /// Completes the existing invite with its stable ID and clears its claim to unread attention.
    private func settleInvite(
        _ result: ActivityInvitationOutcome, room: RoomNid, epoch: Int64, effect: StatementEffect, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(ActivityInviteSQL.settle, Parameters(room, epoch, ActivityReasons.invitation.rawValue, result), effectIfMatched: effect)
    }

    private func wasJoined(_ placement: EventPlacement, in context: ActivityIntakeRoom, txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        let bindings = Parameters(context.nid, configuration.account.rawValue, placement.sequence, placement.key)
        if let previous = try txn.query(HistoryOwnMemberQuery.nearestEarlier, bindings).first { return previous.membership == "join" }
        guard let later = try txn.query(HistoryOwnMemberQuery.nearestLater, bindings).first else { return true }
        return later.previous.map { $0 == "join" } ?? (later.membership == "leave" || later.membership == "ban")
    }

    private func readablePost(_ event: StoredEvent, room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> PushableEvent? {
        guard let envelope = event.envelope,
            let read = try PushableEvent.read(event.nid, type: event.type, envelope: envelope.root, room: room, plaintext: configuration.plaintext, in: txn),
            let content = read.content, Self.supports(read.decryptedType ?? event.type, content: content)
        else { return nil }
        return read
    }

    /// Activity evaluates legacy content rules against the message's authored text. Normal delivery retains the
    /// original wire body and every rule still sees the same authoritative sender, relation and routing facts.
    private static func activityText(of read: PushableEvent) -> PushableEvent {
        guard read.type == "m.room.message", let content = read.content,
            content["format"] != nil || content["m.relates_to"]?["m.in_reply_to"] != nil,
            let message = try? RoomMessageContent(json: content)
        else { return read }
        return read.overridingBody(with: PlainProjection.attentionText(of: RichContent.document(for: message)))
    }

    /// Edits only affect explicit mentions. Legacy rules apply to the original message.
    private func mentions(
        in message: JSONView, sender: UserId, context: ActivityIntakeRoom, original: PushableEvent?
    ) -> ActivityReasons {
        let addressed = message["m.mentions"]
        var reasons = ActivityReasons()
        if ((try? addressed?.member("user_ids").elements()) ?? []).contains(where: { (try? $0.string()) == configuration.account.rawValue }) {
            reasons.insert(.personalMention)
        }
        if (try? addressed?.member("room").bool()) == true {
            let context = context.facts.context(sender: sender)
            if case .known(let powers) = context.notificationPowers, case .known(let power) = context.senderPower,
                let level = powers.requiredLevel(for: .room), power.satisfies(level)
            {
                reasons.insert(.roomMention)
            }
        }
        guard let original else { return reasons }
        let evaluation = Notability.classify(
            Self.activityText(of: original), state: .intact, rules: account.rules,
            context: context.facts.context(sender: sender), ignored: account.ignored)
        guard case .notify(let presentation) = evaluation.push, presentation.highlight == .highlight else { return reasons }
        switch presentation.rule.rawValue {
        case ".m.rule.is_user_mention", ".m.rule.contains_user_name", ".m.rule.contains_display_name":
            if addressed == nil { reasons.insert(.personalMention) }
        case ".m.rule.roomnotif", ".m.rule.is_room_mention":
            if addressed == nil { reasons.insert(.roomMention) }
        default:
            if account.rules.content.contains(where: { $0.ruleId == presentation.rule }) {
                reasons.insert(.keyword)
            } else if reasons.isEmpty {
                reasons.insert(.otherHighlight)
            }
        }
        return reasons
    }

    private func groupKey(id: EventId, root: EventNid?, in context: ActivityIntakeRoom, direct: Bool, time: Int64, txn: borrowing WriteTransaction)
        throws(StoreFailure) -> String
    {
        let day = time / 86_400_000
        if let root, case .interned(let rootID) = try txn.identifier(of: root) {
            return "thread/\(day)/\(context.id.rawValue)/\(rootID.rawValue)"
        }
        if direct { return "direct/\(day)/\(context.id.rawValue)" }
        return id.rawValue
    }

    private static func supports(_ type: String, content: JSONView) -> Bool {
        switch type {
        case "m.sticker", "m.poll.start", "org.matrix.msc3381.poll.start": true
        case "m.room.message":
            (try? content.member("msgtype").string()).map { $0.hasPrefix("m.") && $0 != "m.key.verification.request" } ?? false
        default: false
        }
    }

    /// The ledger independently records where a comparable event was placed relative to the membership horizon.
    /// A notification gap fill uses the pagination importer, so the raw event's first-arrival code cannot tell it
    /// apart from someone scrolling through older history. OS posting and ranking decisions have no bearing here.
    private static func observedArrival(of event: EventNid, room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard let candidate = try txn.query(CandidateQuery.bySubject, Parameters(room.value, event.value)).first,
            candidate.source == .timeline, candidate.state != .suppressed(.missedWhileIgnored), candidate.state != .withdrawn(.senderIgnored)
        else { return false }
        return candidate.placement == .stream || candidate.placement == .notificationGapFill
    }
}

private struct ActivityIntakeRoom {
    let id: RoomId
    let nid: RoomNid
    let epoch: Int64
    let facts: RoomPushFacts
    let direct: Bool
    let interest: ActivityRoomInterest?
    let setting: RoomNotificationSetting

    var delivery: ActivityPost.Delivery {
        switch setting {
        case .mute: .muted
        case .mentionsAndKeywords: .highlights
        case .defaultSetting, .allMessages: .all
        }
    }
}

private struct ActivityStoredPost {
    let event: StoredEvent
    let placement: EventPlacement
}
