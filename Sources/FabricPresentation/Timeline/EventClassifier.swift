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
/// pipeline, so every surface renders the same document; the edited content (DC 8.3) replaces the original. A reply
/// carries its quote (DC 8.6): the target classified by the same rules, or the placeholder of its fetch by ID.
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
        }
    }

    /// How `event` shows wherever it is shown.
    private func classifyShown(_ event: SourceEvent) -> ClassifiedEvent {
        let header = header(of: event)
        guard event.redaction == .none else {
            if let target = Self.policyTarget(event.type), Self.isStateLike(event) {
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
            return .visible(.undecryptable(header, reason))
        case .pending, .defective:
            return .visible(.awaitingDecryption(header))
        }
    }

    /// How content of `type` shows. A moderation policy rule shows as a state tile whatever its content: one that
    /// names no entity, or does not decode, is a removed rule (`moderation_policies.md`).
    private func classify(type: EventType, raw: ContentBytes, event: SourceEvent, header: EventHeader) -> ClassifiedEvent {
        if let target = Self.policyTarget(type), Self.isStateLike(event) {
            let outcome: ModerationPolicyOutcome
            if case .content(let bytes) = raw, let document = try? JSONDocument.parse(bytes) {
                outcome = ModerationPolicyTile.of(target, content: document.root)
            } else {
                outcome = .removed
            }
            return .visible(.stateChange(StateChangeItem(header: header, change: .policyRule(target, outcome))))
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

    /// How decoded content shows.
    private func classify(_ content: EventContent, event: SourceEvent, header: EventHeader) -> ClassifiedEvent {
        switch content {
        case .message(let message):
            guard message.relatesTo?.relationType != .replace, !serverNotices.ignores(message.kind) else {
                return .hidden
            }
            return .visible(self.message(message, event: event, header: header))
        case .sticker(let sticker):
            let media = MediaMessage(url: sticker.url, file: sticker.file, info: sticker.info)
            return .visible(.media(MediaItem(header: header, kind: .sticker, media: media, body: UserText(sticker.body))))
        case .callInvite(let invite):
            let media: CallMedia = invite.offer.sdp.contains("m=video") ? .video : .voice
            return .visible(.call(CallItem(header: header, event: Self.inviteKind(media, invitee: invite.invitee, ignored: event.ignoredRing))))
        case .callAnswer:
            return .visible(.call(CallItem(header: header, event: .answered)))
        case .callHangup:
            return .visible(.call(CallItem(header: header, event: .ended)))
        case .callReject:
            return .visible(.call(CallItem(header: header, event: .rejected)))
        case .pollStart(let poll):
            return .visible(.poll(PollItem(header: header, question: UserText(Self.plainText(of: poll.poll.question.value)))))
        case .member(let member):
            return .membership(StateChangeItem(header: header, change: .membership(membershipChange(member, event: event))))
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
        case .reaction, .redaction, .callCandidates, .callNegotiate, .callSelectAnswer, .callStreamMetadataChanged, .pollResponse, .pollEnd,
            .encrypted, .guestAccess, .serverACL, .thirdPartyInvite, .imagePack, .spaceChild, .spaceParent, .direct,
            .fullyRead, .ignoredUserList, .markedUnread, .tag, .pushRules, .receipt, .typing, .presence, .recentEmoji, .imagePackRooms,
            .invitePermissionConfig, .acceptedTerms, .identityServer, .keyBackup, .secretStorageDefaultKey, .secretStorageKey,
            .encryptedSecret, .dummy, .roomKey, .forwardedRoomKey, .roomKeyWithheld, .roomKeyRequest, .secretRequest, .secretSend,
            .roomKeyBundle, .verification:
            return .hidden
        }
    }

    /// The item of an `m.room.message`, with an edit's replacement content when one applies (DC 8.3).
    private func message(_ original: RoomMessageContent, event: SourceEvent, header: EventHeader) -> TimelineItemContent {
        let shown = Self.replacement(of: event.edit).flatMap { serverNotices.ignores($0.kind) ? nil : $0 } ?? original
        let reply: ReplyMark =
            switch event.reply {
            case .none: .none
            case .to(let target, let source): .to(ReplyQuote(event: target, target: referenced(source)))
            }
        switch shown.kind {
        case .text, .unknown:
            return .message(Self.messageItem(shown, header: header, style: .text, reply: reply))
        case .notice:
            return .message(Self.messageItem(shown, header: header, style: .notice, reply: reply))
        case .emote:
            return .message(Self.messageItem(shown, header: header, style: .emote, reply: reply))
        case .serverNotice:
            return .message(Self.messageItem(shown, header: header, style: .serverNotice, reply: reply))
        case .image(let media):
            return .media(MediaItem(header: header, kind: .image, media: media, body: UserText(shown.body)))
        case .video(let media):
            return .media(MediaItem(header: header, kind: .video, media: media, body: UserText(shown.body)))
        case .audio(let media):
            return .media(MediaItem(header: header, kind: .audio, media: media, body: UserText(shown.body)))
        case .file(let media):
            return .media(MediaItem(header: header, kind: .file, media: media, body: UserText(shown.body)))
        case .location(let location):
            return .location(LocationItem(header: header, body: UserText(shown.body), geoUri: location.geoUri))
        case .keyVerificationRequest:
            return .verificationRequest(header)
        }
    }

    /// The message item of the shown revision `shown`, with its document and the mentions it makes.
    private static func messageItem(_ shown: RoomMessageContent, header: EventHeader, style: MessageStyle, reply: ReplyMark) -> MessageItem {
        let document = RichContent.document(for: shown)
        return MessageItem(header: header, style: style, document: document, mentions: mentions(of: shown, document: document), reply: reply)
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

    /// The membership change an `m.room.member` event states, read against its `unsigned.prev_content`.
    private func membershipChange(_ member: MemberContent, event: SourceEvent) -> MembershipChange {
        let subject = Self.stateKey(of: event.raw).flatMap { try? UserId($0) } ?? event.sender
        let previous = Self.previousMembership(of: event.raw)
        let kind: MembershipChangeKind =
            switch (member.membership, previous) {
            case (.join, .join): .profileChanged
            case (.join, _): .joined
            case (.invite, _): .invited
            case (.knock, _): .knocked
            case (.ban, _): .banned
            case (.leave, .ban): .unbanned
            case (.leave, .invite) where subject == event.sender: .declinedInvite
            case (.leave, .invite): .inviteWithdrawn
            case (.leave, _) where subject != event.sender: .kicked
            case (.leave, _): .left
            case (.unknown, _): .other
            }
        return MembershipChange(subject: subject, subjectName: member.displayName.map(UserText.init), kind: kind)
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
        return EventHeader(
            event: event.id, sender: event.sender, senderLabel: label, authorship: event.sender == account ? .own : .others,
            timestamp: event.timestamp, time: formatter.time(of: event.timestamp), edit: edit,
            reactions: event.reactions.map(Self.reaction), thread: thread)
    }

    /// One reaction group as shown.
    private static func reaction(_ group: ReactionGroup) -> ReactionItem {
        let own: OwnReactionMark =
            switch group.own {
            case .none: .none
            case .confirmed: .reacted
            case .outgoing: .sending
            }
        return ReactionItem(key: group.key, count: group.count, own: own)
    }

    /// The replacement content of a confirmed edit, when it carries a valid `m.new_content`.
    private static func replacement(of edit: EditSource) -> RoomMessageContent? {
        let bytes: [UInt8]
        switch edit {
        case .unedited, .edited(.notDecrypted): return nil
        case .edited(.clear(let envelope)):
            guard case .content(let content) = contentOf(envelope.raw) else {
                return nil
            }
            bytes = content
        case .edited(.decrypted(let contents)): bytes = contents.content.bytes
        }
        guard let document = try? JSONDocument.parse(bytes), case .valid(let message, _) = Decoded<RoomMessageContent>.decode(from: document.root),
            case .valid(let replacement, _)? = message.replacementContent()
        else {
            return nil
        }
        return replacement
    }

    /// The `content` member of a stored envelope.
    private static func contentOf(_ raw: [UInt8]) -> ContentBytes {
        guard let document = try? JSONDocument.parse(raw), let content = try? document.root.member("content") else {
            return .missing
        }
        return .content(content.raw.bytes)
    }

    /// The `state_key` of a stored envelope.
    private static func stateKey(of raw: [UInt8]) -> String? {
        guard let document = try? JSONDocument.parse(raw), let key = try? document.root.member("state_key") else {
            return nil
        }
        return try? key.string()
    }

    /// The membership of `unsigned.prev_content`, when the server sent one.
    private static func previousMembership(of raw: [UInt8]) -> MembershipState? {
        guard let document = try? JSONDocument.parse(raw), let unsigned = try? document.root.member("unsigned"),
            let previous = try? unsigned.member("prev_content"), let member = try? MemberContent(json: previous)
        else {
            return nil
        }
        return member.membership
    }

    /// The plain text of an extensible-events text value: a string, or the `text/plain` (or untyped) entry of a list.
    private static func plainText(of value: JSONValue) -> String {
        switch value {
        case .string(let text):
            return text
        case .array(let entries):
            for case .object(let entry) in entries {
                let mime: String? = if case .string(let type)? = entry["mimetype"] { type } else { nil }
                if mime == nil || mime == "text/plain", case .string(let body)? = entry["body"] {
                    return body
                }
            }
            return ""
        case .null, .bool, .number, .object:
            return ""
        }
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
        ["m.room.message", "m.room.encrypted", "m.sticker", "m.poll.start", "m.call.invite"].contains(type)
    }

    /// Whether the event is a state event (its envelope has a state key).
    private static func isStateLike(_ event: SourceEvent) -> Bool {
        stateKey(of: event.raw) != nil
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

/// The `content` member of an envelope.
nonisolated private enum ContentBytes {
    /// Its bytes.
    case content([UInt8])
    /// The envelope has no readable `content`.
    case missing
}
