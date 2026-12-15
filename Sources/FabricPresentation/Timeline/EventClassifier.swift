internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricNotify
internal import FabricProtocol
internal import FabricRichText
internal import FabricStore
internal import FabricSync

/// Decides how one stored event shows in a timeline (DC 7.8 "Displayable items"; ES 1.8.5): as an item, as a
/// membership change that may collapse with its neighbours, or not at all.
///
/// The rules: thread replies show only in their thread; edits, reactions, redactions, call negotiation and poll
/// responses are folded into the events they relate to and never show themselves; redacted messages show as
/// redacted; encrypted events show their decrypted payload, a typed undecryptable reason, or "waiting for the key";
/// unknown state is hidden, unknown messages show as unsupported rows. Content goes through FabricRichText's one
/// pipeline, so every surface renders the same document; the edited content (DC 8.3) replaces the original. An edit
/// is recognised from its cleartext `m.relates_to` (`event_replacements.md` 78, 119), so a decrypted edit folds as a
/// clear one does; an edit the relations index refused shows as an ordinary message of its own (spec: invalid
/// relations are ignored and the events shown independently). A reply of any content kind carries its quote (DC 8.6,
/// `rich_replies.md` since v1.3): the target classified by the same rules, or the placeholder of its fetch by ID.
/// Membership lines follow the `m.room.member` transition table (DESIGN C11): the previous membership is
/// `unsigned.prev_content`'s, `leave` when absent, and the no-change and must-never-happen cells show nothing.
/// An `m.server_notice` message shows with the server-notice style only in the server-notices room; anywhere else
/// clients must ignore it (spec `server_notices.md`, DC 9.9), so it is hidden and an edit into one is ignored.
/// Every input yields a row or nothing, never a failure (C97).
nonisolated struct EventClassifier {
    /// The account's own user.
    let account: UserId
    /// Which timeline is built.
    let thread: ThreadSelection
    /// Whether the timeline's room is the server-notices room.
    let serverNotices: ServerNoticeRoom
    /// The formatter of times.
    let formatter: TimeFormatter
    var documents: TimelineDocuments? = nil

    /// How `event` shows.
    func classify(_ event: SourceEvent) -> ClassifiedEvent {
        if case .main = thread, case .thread = event.assignment {
            return .hidden
        }
        return classifyShown(event)
    }

    /// How an event a row refers to shows (DC 8.5, 8.6): a stored one as its own row would in any timeline, a missing
    /// one as the placeholder of its fetch.
    func referenced(_ source: ReferencedSource) -> ReferencedEvent {
        switch source {
        case .stored(let event):
            switch classifyShown(event) {
            case .visible(let content): .shown(content)
            case .membership(let change): .shown(.stateChange(change))
            case .hidden: .notShown
            }
        case .missing(let missing):
            .missing(missing)
        case .blocked:
            .blocked
        }
    }

    /// How `event` shows wherever it is shown.
    private func classifyShown(_ event: SourceEvent) -> ClassifiedEvent {
        if Self.foldsAsEdit(event) {
            return .hidden
        }
        let header = header(of: event)
        guard event.redaction == .none else {
            if event.removedRelation == .changedAnother {
                return .hidden
            }
            if let target = Self.policyTarget(event.type), Self.isRoomState(event) {
                return .visible(.stateChange(StateChangeItem(header: header, change: .policyRule(target, .removed))))
            }
            return Self.isMessageLike(event.type.rawValue) ? .visible(.redacted(header)) : .hidden
        }
        switch event.decryption {
        case .notEncrypted:
            return classify(type: event.type, raw: Self.contentOf(event.raw), event: event, header: header)
        case .decrypted(let contents):
            return classify(type: contents.type, raw: .content(contents.content.bytes), event: event, header: header)
        case .undecryptable(let reason):
            return Self.foldsUnreadable(event) ? .hidden : .visible(.undecryptable(header, reason))
        case .pending, .defective:
            return Self.foldsUnreadable(event) ? .hidden : .visible(.awaitingDecryption(header))
        }
    }

    /// How content of `type` shows. A moderation policy rule shows as a state tile whatever its content: one that
    /// names no entity, or does not decode, is a removed rule (`moderation_policies.md`). The policy server and a
    /// third-party invitation read their content leniently too: a wiped one is a removal (`LenientState`).
    private func classify(type: EventType, raw: ContentBytes, event: SourceEvent, header: EventHeader) -> ClassifiedEvent {
        // A reaction, a poll's answer or end and a verification step fold into what they relate to (`FoldedEvents`, the
        // list the unread count reads too).
        if FoldedEvents.folds(type: type.rawValue) {
            return .hidden
        }
        // The steps of an in-room verification (`ready`, `start`, `accept`, `key`, `mac`, `done`, `cancel`) are part of
        // the request's flow, whose line the request's row says (3.14.7): none shows, whether or not its content decodes
        // (a decrypted step keeps its `m.relates_to` in the clear only, so its payload alone names no flow).
        if VerificationEventType(wireValue: type.rawValue) != nil {
            return .hidden
        }
        if let target = Self.policyTarget(type), Self.isRoomState(event) {
            let outcome: ModerationPolicyOutcome
            if case .content(let bytes) = raw, let document = try? JSONDocument.parse(bytes) {
                outcome = ModerationPolicyTile.of(target, content: document.root)
            } else {
                outcome = .removed
            }
            return .visible(.stateChange(StateChangeItem(header: header, change: .policyRule(target, outcome))))
        }
        if Self.isRoomState(event), let change = LenientState.change(of: type, envelope: event.raw) {
            return .visible(.stateChange(StateChangeItem(header: header, change: change)))
        }
        guard case .content(let bytes) = raw, let document = try? JSONDocument.parse(bytes) else {
            return Self.isStateLike(event) ? .hidden : .visible(.unsupported(header, .malformed))
        }
        switch EventContent.decode(type: type, from: document.root) {
        case .valid(let content, _):
            return classify(content, event: event, header: header)
        case .unrecognized:
            return Self.isStateLike(event) ? .hidden : .visible(.unsupported(header, .unknownType(type)))
        case .malformed:
            return Self.isStateLike(event) ? .hidden : .visible(.unsupported(header, .malformed))
        }
    }

    /// The card of a poll start (DESIGN C44): its question, its first twenty answers, its kind (an absent or unknown
    /// kind is undisclosed, MSC3381), its selection limit, the results `read` holds and their voters' `faces`.
    static func poll(
        _ definition: PollDefinition, header: EventHeader, reply: ReplyMark, read: PollRead?, faces: [String: [PollVoter]] = [:]
    ) -> PollItem {
        var item = PollItem(header: header, question: UserText(definition.question.plainText ?? ""), reply: reply)
        item.answers = definition.answers.prefix(PollTally.answerLimit).map { answer in
            PollItemAnswer(id: answer.id, text: UserText(answer.text.plainText ?? ""))
        }
        item.disclosure = if case .disclosed? = definition.pollKind { .disclosed } else { .undisclosed }
        item.maxSelections = max(1, Int(clamping: definition.maxSelections ?? 1))
        if case .tally(let tally)? = read {
            item.tally = tally
            item.faces = faces
        }
        return item
    }

    /// How decoded content shows. Content that speaks for the room's state shows its line only on a real state event
    /// (`isRoomState`): a message event of a state type, or a decrypted payload of one, changed nothing in the room and
    /// shows nothing.
    private func classify(_ content: EventContent, event: SourceEvent, header: EventHeader) -> ClassifiedEvent {
        if Self.speaksForRoomState(content), !Self.isRoomState(event) {
            return .hidden
        }
        switch content {
        case .message(let message):
            guard !serverNotices.ignores(message.kind) else {
                return .hidden
            }
            return .visible(self.message(message, event: event, header: header))
        case .sticker(let sticker):
            let media = MediaMessage(url: sticker.url, file: sticker.file, info: sticker.info)
            return .visible(
                .media(
                    MediaItem(
                        header: header, kind: .sticker, media: media, body: UserText(sticker.body), caption: nil, reply: reply(of: event),
                        mentionsOfYou: mentionsOfYou(event, document: nil))))
        case .callInvite(let invite):
            let media: CallMedia = invite.offer.sdp.contains("m=video") ? .video : .voice
            return .visible(
                .call(CallItem(header: header, call: invite.identity.callId, event: Self.inviteKind(media, invitee: invite.invitee, ignored: event.ignoredRing))))
        case .callAnswer(let answer):
            return .visible(.call(CallItem(header: header, call: answer.identity.callId, event: .answered)))
        case .callHangup(let hangup):
            return .visible(.call(CallItem(header: header, call: hangup.identity.callId, event: .ended)))
        case .callReject(let reject):
            return .visible(.call(CallItem(header: header, call: reject.identity.callId, event: .rejected)))
        case .pollStart(let poll):
            let shown = Self.pollReplacement(of: event.edit).map { Self.worded(poll.poll, as: $0) } ?? poll.poll
            return .visible(.poll(Self.poll(shown, header: header, reply: reply(of: event), read: event.poll, faces: event.pollFaces)))
        case .member(let member):
            guard let change = MembershipTable.change(member, event: event) else {
                return .hidden
            }
            let item = StateChangeItem(header: header, change: .membership(change))
            switch change.folding {
            case .folds: return .membership(item)
            case .standsAlone: return .visible(.stateChange(item))
            }
        case .roomName(let name):
            return .visible(.stateChange(StateChangeItem(header: header, change: .roomName(name.name.isEmpty ? nil : UserText(name.name)))))
        case .roomTopic(let topic):
            return .visible(.stateChange(StateChangeItem(header: header, change: .topic(topic.topic.isEmpty ? nil : UserText(topic.topic)))))
        case .roomAvatar:
            return .visible(.stateChange(StateChangeItem(header: header, change: .avatar)))
        case .roomEncryption:
            return .visible(.stateChange(StateChangeItem(header: header, change: .encryptionEnabled)))
        case .roomCreate:
            return .visible(.stateChange(StateChangeItem(header: header, change: .created)))
        case .joinRules:
            return .visible(.stateChange(StateChangeItem(header: header, change: .joinRules)))
        case .historyVisibility:
            return .visible(.stateChange(StateChangeItem(header: header, change: .historyVisibility)))
        case .powerLevels:
            return .visible(.stateChange(StateChangeItem(header: header, change: .powerLevels)))
        case .pinnedEvents:
            return .visible(.stateChange(StateChangeItem(header: header, change: .pinnedEvents)))
        case .canonicalAlias:
            return .visible(.stateChange(StateChangeItem(header: header, change: .canonicalAlias)))
        case .tombstone(let tombstone):
            return .visible(.stateChange(StateChangeItem(header: header, change: .tombstone(tombstone.replacementRoom))))
        case .roomPolicy(let policy):
            return .visible(.stateChange(StateChangeItem(header: header, change: .policyServer(policy.via.isEmpty ? nil : UserText(policy.via)))))
        case .policyRule(let target, let rule):
            return .visible(.stateChange(StateChangeItem(header: header, change: .policyRule(target, ModerationPolicyTile.of(target, rule: rule)))))
        case .serverACL(let acl):
            return .visible(.stateChange(StateChangeItem(header: header, change: .serverACL(ServerACLDiff.change(to: acl, envelope: event.raw)))))
        case .reaction, .redaction, .callCandidates, .callNegotiate, .callSelectAnswer, .callStreamMetadataChanged, .pollResponse, .pollEnd,
            .encrypted, .guestAccess, .thirdPartyInvite, .imagePack, .spaceChild, .spaceParent, .direct,
            .fullyRead, .ignoredUserList, .markedUnread, .tag, .pushRules, .receipt, .typing, .presence, .recentEmoji, .imagePackRooms,
            .invitePermissionConfig, .acceptedTerms, .identityServer, .keyBackup, .secretStorageDefaultKey, .secretStorageKey,
            .encryptedSecret, .dummy, .roomKey, .forwardedRoomKey, .roomKeyWithheld, .roomKeyRequest, .secretRequest, .secretSend,
            .roomKeyBundle, .verification:
            return .hidden
        }
    }

    /// The item of an `m.room.message`, with an edit's replacement content when one applies (DC 8.3). An edit the
    /// relations index refused shows its own top-level content (its "* …" fallback body).
    private func message(_ original: RoomMessageContent, event: SourceEvent, header: EventHeader) -> TimelineItemContent {
        let shown = shownMessage(original, editedBy: event.edit)
        let reply = reply(of: event)
        switch shown.kind {
        case .text, .unknown:
            return .message(messageItem(shown, event: event, header: header, style: .text, reply: reply))
        case .notice:
            return .message(messageItem(shown, event: event, header: header, style: .notice, reply: reply))
        case .emote:
            return .message(messageItem(shown, event: event, header: header, style: .emote, reply: reply))
        case .serverNotice:
            return .message(messageItem(shown, event: event, header: header, style: .serverNotice, reply: reply))
        case .image(let media):
            return .media(mediaItem(shown, media: media, kind: .image, event: event, header: header, reply: reply))
        case .video(let media):
            return .media(mediaItem(shown, media: media, kind: .video, event: event, header: header, reply: reply))
        case .audio(let media):
            return .media(mediaItem(shown, media: media, kind: .audio, event: event, header: header, reply: reply))
        case .file(let media):
            return .media(mediaItem(shown, media: media, kind: .file, event: event, header: header, reply: reply))
        case .location(let location):
            return .location(LocationItem(header: header, body: UserText(shown.body), geoUri: location.geoUri, reply: reply))
        case .keyVerificationRequest:
            let line =
                event.verification
                ?? VerificationRequestLine(
                    direction: event.sender == account ? .outgoing : .incoming, peer: UserText(event.sender.rawValue), outcome: .notOnThisMac)
            return .verificationRequest(header, line)
        }
    }

    /// Whether a search excerpt should already use the notice style, before its message row is prepared.
    func showsNotice(_ event: SourceEvent) -> Bool {
        guard event.redaction == .none else { return false }
        let raw: JSONView?
        switch event.decryption {
        case .notEncrypted where event.type.rawValue == "m.room.message":
            raw = (try? JSONDocument.parse(event.raw))?.root["content"]
        case .decrypted(let message) where message.type.rawValue == "m.room.message":
            raw = (try? JSONDocument.parse(message.content.bytes))?.root
        default:
            return false
        }
        guard let raw, let message = try? RoomMessageContent(json: raw) else { return false }
        if case .notice = shownMessage(message, editedBy: event.edit).kind { return true }
        return false
    }

    /// The original or the confirmed replacement that a message body draws.
    private func shownMessage(_ original: RoomMessageContent, editedBy edit: EditSource) -> RoomMessageContent {
        Self.replacement(of: edit).flatMap { serverNotices.ignores($0.kind) ? nil : $0 } ?? original
    }

    /// The quote of the event `event` replies to, read from the original's cleartext relation whatever the shown
    /// revision says (an edit carries no `m.in_reply_to`, and one inside `m.new_content` is ignored).
    private func reply(of event: SourceEvent) -> ReplyMark {
        switch event.reply {
        case .none: .none
        case .to(let target, let source): .to(ReplyQuote(event: target, target: referenced(source), thread: Self.threadRoot(of: source)))
        }
    }

    /// The root of the thread a stored reply target is a reply in; nil for the main timeline, an assignment still
    /// waiting on its related event, and a target not stored or hidden.
    private static func threadRoot(of source: ReferencedSource) -> EventId? {
        guard case .stored(let original) = source, case .thread(let root) = original.assignment else {
            return nil
        }
        return root
    }

    private func document(of revision: RoomMessageContent, for event: EventId) -> RichDocument {
        RichContent.document(for: revision) { html in
            documents?.document(html: html, for: event) ?? RichContent.document(html: html)
        }
    }

    /// The message item of the shown revision `shown`, with its document and the mentions it makes.
    private func messageItem(_ shown: RoomMessageContent, event: SourceEvent, header: EventHeader, style: MessageStyle, reply: ReplyMark)
        -> MessageItem
    {
        let document = document(of: shown, for: header.event)
        let editingBody: UserText?
        if header.authorship == .own {
            let hasReplyFallback = shown.relatesTo?.inReplyTo != nil && (shown.body.hasPrefix("> <@") || shown.body.hasPrefix("> * <@"))
            editingBody = UserText(hasReplyFallback ? ReplyFallback.strip(body: shown.body) : shown.body)
        } else {
            editingBody = nil
        }
        return MessageItem(
            header: header, style: style, document: document, editingBody: editingBody,
            mentions: Self.mentions(of: shown, document: document), reply: reply,
            mentionsOfYou: mentionsOfYou(event, document: document, marks: .drawnText))
    }

    /// The media item of the shown revision: its caption when `filename` is present, non-empty and differs from `body`
    /// (`instant_messaging.md` 355 to 389), the caption's formatted form preferred.
    private func mediaItem(
        _ shown: RoomMessageContent, media: MediaMessage, kind: MediaKind, event: SourceEvent, header: EventHeader, reply: ReplyMark
    ) -> MediaItem {
        guard let filename = media.filename, !filename.isEmpty, filename != shown.body else {
            return MediaItem(
                header: header, kind: kind, media: media, body: UserText(shown.body), caption: nil, reply: reply,
                mentionsOfYou: mentionsOfYou(event, document: nil), voice: kind == .audio ? VoiceClip.of(shown.extensions) : nil)
        }
        let document = document(of: shown, for: header.event)
        let caption = MessageCaption(document: document, mentions: Self.mentions(of: shown, document: document))
        // The row draws the file name over the media, never the caption, so no pill of the caption shows: its mentions
        // are read from no drawn text, and a highlighted picture whose caption names the user or `@room` keeps the badge.
        return MediaItem(
            header: header, kind: kind, media: media, body: UserText(shown.body), caption: caption, reply: reply,
            mentionsOfYou: mentionsOfYou(event, document: nil), voice: kind == .audio ? VoiceClip.of(shown.extensions) : nil)
    }

    /// How the message mentions the account's user (A123): the pills of `document` that name the user, on a message
    /// someone else sent, whether it shows an `@room` pill and, apart from them, whether the push rules highlighted it;
    /// with `marks` of `.drawnText`, a highlighted message names the words its keyword rules match in the text its row
    /// draws of `document` (`KeywordHighlights.marked(in:)`), which the body marks (`messages/025`). The raw `body` is
    /// never read for them: a reply's fallback is not drawn, so a keyword only the fallback holds would mark nothing and
    /// still hide the badge.
    private func mentionsOfYou(_ event: SourceEvent, document: RichDocument?, marks: KeywordMarks = .nothing) -> MentionsOfYou {
        guard event.sender != account else {
            return .unmentioned
        }
        let shown = document.map(MentionExtractor.mentions(in:))
        let pills: OwnPills = if let shown, shown.users.contains(account) { .naming(account) } else { .none }
        let keywords: [String] =
            switch (event.highlight, marks, document) {
            case (.highlighted, .drawnText, let document?): event.keywords.marked(in: document)
            case (.notHighlighted, _, _), (_, .nothing, _), (_, .drawnText, nil): []
            }
        return MentionsOfYou(pills: pills, highlight: event.highlight, roomPill: shown?.room ?? .absent, keywords: keywords)
    }

    /// What a call invite says: an invite whose ring the ledger suppressed is shown as ignored with its reason (spec
    /// `voip_events.md` "Invitees"); one for another member names them, and one recorded so without an `invitee`
    /// (which the ledger never records) shows as an invite.
    private static func inviteKind(_ media: CallMedia, invitee: UserId?, ignored: IgnoredRingReason?) -> CallEventKind {
        switch ignored {
        case .none: return .invited(media)
        case .publicRoom?: return .ignored(media, .publicConversation)
        case .silentByRules?: return .ignored(media, .notificationSettings)
        case .notForMe?:
            guard let invitee else {
                return .invited(media)
            }
            return .ignored(media, .forAnotherMember(invitee))
        }
    }

    /// The mentions `shown` makes: its own `m.mentions` (users without duplicates, `room` only when `true`), or the
    /// pills of its document when it carries none or a malformed one, as receivers read a legacy event (DC 21.4).
    private static func mentions(of shown: RoomMessageContent, document: RichDocument) -> DocumentMentions {
        guard let declared = shown.mentions else {
            return MentionExtractor.mentions(in: document)
        }
        let users = (declared.userIds ?? []).reduce(into: [UserId]()) { users, user in
            if !users.contains(user) {
                users.append(user)
            }
        }
        return DocumentMentions(users: users, room: declared.room == true ? .present : .absent)
    }

    /// The header of an event row.
    private func header(of event: SourceEvent) -> EventHeader {
        let label: SenderLabel =
            switch event.senderName {
            case .named(let name): .named(name)
            case .notNamed: .userId(event.sender)
            }
        let edit: EditMark =
            switch event.edit {
            case .unedited: .unedited
            case .edited(.notDecrypted): .editNotDecrypted
            case .edited: .edited
            }
        let thread: ThreadMark =
            switch event.thread {
            case .noReplies: .none
            case .summary(let summary): .root(replies: summary.replies, participation: summary.participation)
            }
        var header = EventHeader(
            event: event.id, sender: event.sender, senderLabel: label, authorship: event.sender == account ? .own : .others,
            timestamp: event.timestamp, time: formatter.time(of: event.timestamp), edit: edit,
            reactions: event.reactions.map { Self.reaction($0, reactors: event.reactors[$0.groupKey]) }, thread: thread, authenticity: Self.authenticity(of: event),
            pendingRedaction: event.pendingRedaction, rooting: event.rooting)
        header.day = try? formatter.dayStamp(of: event.timestamp)
        header.editedAt = event.editedAt
        header.editedDay = event.editedAt.flatMap { try? formatter.dayStamp(of: $0) }
        header.senderAvatar = event.senderAvatar
        header.senderAside = event.senderAside
        header.pinned = event.pinned
        header.heldRelation = event.heldRelation
        if case .root = thread, let repliers = event.repliers {
            let moment = LastReplyText.moment(of: repliers.latest, formatter: formatter)
            header.replies = RepliesSummary(
                repliers: repliers.repliers, day: moment.day, time: moment.time, stamp: try? formatter.dayStamp(of: repliers.latest),
                unread: repliers.unread)
        }
        return header
    }

    /// The authenticity of the content the row shows: a decrypted edit's when its replacement applies, the event's
    /// own otherwise.
    private static func authenticity(of event: SourceEvent) -> AuthenticityMark {
        if case .edited(.decrypted(_, let authenticity)) = event.edit, replacement(of: event.edit) != nil {
            return .decrypted(authenticity)
        }
        return event.authenticity
    }

    /// Whether `event`, which this Mac cannot read yet, is no message of its own by the relation it carries in the clear
    /// (`FoldedEvents`: a reaction, an edit, a reference): it draws no row, so no "waiting for the key" row appears for
    /// it and then vanishes when the key comes; decrypted, it shows as what it is.
    private static func foldsUnreadable(_ event: SourceEvent) -> Bool {
        guard let document = try? JSONDocument.parse(event.raw), let relation = document.root["content"]?["m.relates_to"] else {
            return false
        }
        return FoldedEvents.foldsUnreadable(relation: try? relation.decode(String.self, at: "rel_type"))
    }

    /// The types whose edits fold into their original: a message, and a poll's start in either spelling (MSC3381).
    private static let editableTypes: Set<String> = ["m.room.message", "m.poll.start", "org.matrix.msc3381.poll.start"]

    /// Whether `event` is an edit that folds into its original (DC 8.3): a message whose cleartext relation is
    /// `m.replace` and that the relations index did not refuse. Its payload type decides once it decrypts; before
    /// that the cleartext relation alone folds it, as the index does. A poll's start is edited like a message.
    private static func foldsAsEdit(_ event: SourceEvent) -> Bool {
        guard case .folded = event.replacement else {
            return false
        }
        switch event.decryption {
        case .notEncrypted: return editableTypes.contains(event.type.rawValue)
        case .decrypted(let contents): return editableTypes.contains(contents.type.rawValue)
        case .pending, .defective, .undecryptable: return true
        }
    }

    /// One reaction group as shown, with its first reactors other than the account when the row read them.
    private static func reaction(_ group: ReactionGroup, reactors: [SenderLabel]?) -> ReactionItem {
        let own: OwnReactionMark =
            switch group.own {
            case .none: .none
            case .confirmed(let annotation): .reacted(annotation)
            case .outgoing(let transaction): .sending(transaction)
            }
        return ReactionItem(key: group.key, count: group.count, own: own, reactors: reactors.map(ReactorNames.named) ?? .notRead)
    }

    /// The replacement content of a confirmed edit, when it carries a valid `m.new_content`. It replaces the
    /// original's content entirely (`event_replacements.md` 130 to 134): nothing of the original merges into it.
    private static func replacement(of edit: EditSource) -> RoomMessageContent? {
        let bytes: [UInt8]
        switch edit {
        case .unedited, .edited(.notDecrypted): return nil
        case .edited(.clear(let envelope)):
            guard case .content(let content) = contentOf(envelope.raw) else {
                return nil
            }
            bytes = content
        case .edited(.decrypted(let contents, _)): bytes = contents.content.bytes
        }
        guard let document = try? JSONDocument.parse(bytes), case .valid(let message, _) = Decoded<RoomMessageContent>.decode(from: document.root),
            case .valid(let replacement, _)? = message.replacementContent()
        else {
            return nil
        }
        return replacement
    }

    /// The poll of a confirmed edit of a poll start, when its `m.new_content` is a readable poll start.
    private static func pollReplacement(of edit: EditSource) -> PollDefinition? {
        let bytes: [UInt8]
        switch edit {
        case .unedited, .edited(.notDecrypted): return nil
        case .edited(.clear(let envelope)):
            guard case .content(let content) = contentOf(envelope.raw) else {
                return nil
            }
            bytes = content
        case .edited(.decrypted(let contents, _)): bytes = contents.content.bytes
        }
        guard let document = try? JSONDocument.parse(bytes), let replacement = try? document.root.member("m.new_content"),
            let start = try? PollStartContent(json: replacement)
        else {
            return nil
        }
        return start.poll
    }

    /// `original` worded as `edited` says: the edited question, and the edited text of each answer whose ID the edit
    /// keeps. The answers, their IDs and order, the kind and the limit stay the original's, which the votes are counted
    /// against (`PollFold`), so an edit changes how a poll reads and never what a vote counts for (MSC3381 leaves edits to
    /// clients; a vote cast before an edit keeps meaning the answer it chose).
    static func worded(_ original: PollDefinition, as edited: PollDefinition) -> PollDefinition {
        var worded = original
        if let question = edited.question.plainText, !question.isEmpty {
            worded.question = edited.question
        }
        worded.answers = original.answers.map { answer in
            guard let text = edited.answers.first(where: { $0.id == answer.id })?.text, text.plainText?.isEmpty == false else {
                return answer
            }
            var reworded = answer
            reworded.text = text
            return reworded
        }
        return worded
    }

    /// The `content` member of a stored envelope.
    private static func contentOf(_ raw: [UInt8]) -> ContentBytes {
        guard let document = try? JSONDocument.parse(raw), let content = try? document.root.member("content") else {
            return .missing
        }
        return .content(content.raw.bytes)
    }

    /// The kind of entity a moderation policy rule type is about, `nil` for any other type.
    private static func policyTarget(_ type: EventType) -> PolicyRuleTarget? {
        switch type.rawValue {
        case "m.policy.rule.user": .user
        case "m.policy.rule.room": .room
        case "m.policy.rule.server": .server
        default: nil
        }
    }

    /// Whether a type is a message that shows as redacted once redacted.
    private static func isMessageLike(_ type: String) -> Bool {
        ["m.room.message", "m.room.encrypted", "m.sticker", "m.poll.start", "org.matrix.msc3381.poll.start", "m.call.invite"].contains(type)
    }

    /// Whether the event is a state event (its envelope has a state key).
    private static func isStateLike(_ event: SourceEvent) -> Bool {
        StateEnvelope(event.raw).stateKey != nil
    }

    /// Whether the event really is a change of the room's state: its envelope has a state key and it came in clear, so
    /// the server applied it under the room's rules. A message event (no state key) of a state type is a message anyone
    /// may send, and an encrypted payload is never state, whatever type it names.
    static func isRoomState(_ event: SourceEvent) -> Bool {
        guard case .notEncrypted = event.decryption else {
            return false
        }
        return isStateLike(event)
    }

    /// Whether decoded content is drawn as a line about the room's state (a membership, a name, the encryption, …),
    /// which only a real state event may draw (`isRoomState`).
    static func speaksForRoomState(_ content: EventContent) -> Bool {
        switch content {
        case .member, .roomName, .roomTopic, .roomAvatar, .roomEncryption, .roomCreate, .joinRules, .historyVisibility, .powerLevels,
            .pinnedEvents, .canonicalAlias, .tombstone, .roomPolicy, .policyRule, .serverACL:
            true
        case .message, .sticker, .callInvite, .callAnswer, .callHangup, .callReject, .pollStart, .reaction, .redaction, .callCandidates,
            .callNegotiate, .callSelectAnswer, .callStreamMetadataChanged, .pollResponse, .pollEnd, .encrypted, .guestAccess,
            .thirdPartyInvite, .imagePack, .spaceChild, .spaceParent, .direct, .fullyRead, .ignoredUserList, .markedUnread, .tag,
            .pushRules, .receipt, .typing, .presence, .recentEmoji, .imagePackRooms, .invitePermissionConfig, .acceptedTerms,
            .identityServer, .keyBackup, .secretStorageDefaultKey, .secretStorageKey, .encryptedSecret, .dummy, .roomKey,
            .forwardedRoomKey, .roomKeyWithheld, .roomKeyRequest, .secretRequest, .secretSend, .roomKeyBundle, .verification:
            false
        }
    }
}

/// How one event shows.
nonisolated enum ClassifiedEvent {
    /// As this item.
    case visible(TimelineItemContent)
    /// As a membership change, which collapses with adjacent ones.
    case membership(StateChangeItem)
    /// Not at all (folded into another event, thread-only, unknown state).
    case hidden
}

/// Which words of a highlighted message its row can mark (`MentionsOfYou.keywords`).
nonisolated private enum KeywordMarks {
    /// The keyword matches of the text the row draws of the message's document: a text, notice or emote.
    case drawnText
    /// None: the row draws no text of the event's document (a media row shows the file, not its caption).
    case nothing
}

/// The `content` member of an envelope.
nonisolated private enum ContentBytes {
    /// Its bytes.
    case content([UInt8])
    /// The envelope has no readable `content`.
    case missing
}
