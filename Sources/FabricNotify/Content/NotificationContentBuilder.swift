package import FabricCore
package import FabricJSON
package import FabricProtocol
package import FabricPush
package import FabricRichText
package import FabricStore
package import FabricVoIP

/// Builds the typed content of notifications at commit time (PN 1.7.10; pure): the room label, the sender label,
/// the preview of the effective content, and the privacy level, which decides what is stored at all.
///
/// | Privacy | Text |
/// |---------|------|
/// | `full` | room, sender, preview |
/// | `senderOnly` | room, sender, no preview |
/// | `hidden` | the account only ("New activity") |
///
/// A decrypted message carries its authenticity's exception (PN 1.7.10's content table, CR-W7-22): from another user's
/// session, the warning naming that user above the preview at `full` and alone at `senderOnly`; from a device its owner
/// has not cross-signed, the sentence with no preview of any kind at `full` and `senderOnly`. `hidden` stays
/// "New activity" whatever the authenticity.
///
/// A sender whose name is not known yet is shown by user ID; the notification is never held for a name.
///
/// ```swift
/// let builder = NotificationContentBuilder(account: key, user: me, storeTag: tag, privacy: .full, vocabulary: words)
/// let request = try builder.message(subject, sender: label, type: type, content: content, authenticity: .standard)
/// ```
package struct NotificationContentBuilder: Sendable {
    /// The account.
    package let account: AccountKey
    /// The account's user.
    package let user: UserId
    /// The store tag.
    package let storeTag: StoreTag
    /// The privacy level.
    package let privacy: NotificationPrivacy
    /// The words the plain projection inserts.
    package let vocabulary: ProjectionVocabulary

    /// A builder from its parts.
    package init(account: AccountKey, user: UserId, storeTag: StoreTag, privacy: NotificationPrivacy, vocabulary: ProjectionVocabulary) {
        self.account = account
        self.user = user
        self.storeTag = storeTag
        self.privacy = privacy
        self.vocabulary = vocabulary
    }

    /// An individual message notification (or its update with the effective content), with the authenticity of the
    /// event whose content it shows. Its Reply is offered only where the account may post (`replies`): a conversation
    /// whose power levels refuse the account's messages gets Mark as Read alone (the `placeholder` category), since a
    /// reply there would only come back as not sent.
    package func message(
        _ subject: MessageSubject, sender: Knowledge<SenderLabel>, type: String, content: JSONView?, authenticity: NotificationAuthenticity,
        mentioned: [String: UserText] = [:],
        replies: ReplyOffer = .offered
    ) throws(StoreFailure) -> PresentationRequest {
        let names = MentionedNames(people: mentioned)
        let claimed = resolved(sender, subject.sender)
        let text: NotificationText
        switch (privacy, authenticity) {
        case (.hidden, _):
            text = .activity(AccountLabel(user: user))
        case (.full, .standard), (.full, .notCrossSigned):
            text = .message(room: subject.room, sender: claimed, preview: preview(type: type, content: content, names: names))
        case (.senderOnly, .standard), (.senderOnly, .notCrossSigned):
            text = .message(room: subject.room, sender: claimed, preview: .hidden)
        case (.full, .otherUsersDevice(let owner)):
            text = .messageViaOtherUsersDevice(room: subject.room, sender: claimed, owner: owner, preview: preview(type: type, content: content, names: names))
        case (.senderOnly, .otherUsersDevice(let owner)):
            text = .messageViaOtherUsersDevice(room: subject.room, sender: claimed, owner: owner, preview: .hidden)
        case (.full, .sentInClear):
            text = .messageNotEncrypted(room: subject.room, sender: claimed, preview: preview(type: type, content: content, names: names))
        case (.senderOnly, .sentInClear):
            text = .messageNotEncrypted(room: subject.room, sender: claimed, preview: .hidden)
        }
        let kind: NotificationCategory =
            switch replies {
            case .offered: .message
            case .notAllowed: .placeholder
            }
        return try request(subject, kind: kind, text: text)
    }

    /// A placeholder for an undecryptable message: room, sender, "New message", never "unable to decrypt" (N7).
    package func placeholder(_ subject: MessageSubject, sender: Knowledge<SenderLabel>) throws(StoreFailure) -> PresentationRequest {
        let text: NotificationText =
            switch privacy {
            case .full, .senderOnly: .newMessage(room: subject.room, sender: resolved(sender, subject.sender))
            case .hidden: .activity(AccountLabel(user: user))
            }
        return try request(subject, kind: .placeholder, text: text)
    }

    /// A MatrixRTC notification Fabric cannot answer.
    package func unsupportedCall(_ subject: MessageSubject, sender: Knowledge<SenderLabel>) throws(StoreFailure) -> PresentationRequest {
        let text: NotificationText =
            switch privacy {
            case .full, .senderOnly: .unsupportedCall(room: subject.room, caller: resolved(sender, subject.sender))
            case .hidden: .activity(AccountLabel(user: user))
            }
        return try request(subject, kind: .unsupportedCall, text: text)
    }

    /// An invite built from stripped state.
    package func invite(room: RoomLabel, roomNid: RoomNid, membershipEpoch: Int64, inviter: SenderLabel) throws(StoreFailure) -> PresentationRequest {
        let text: NotificationText =
            switch privacy {
            case .full, .senderOnly: .invite(room: room, inviter: inviter)
            case .hidden: .activity(AccountLabel(user: user))
            }
        return PresentationRequest(
            identifier: try identifier(.invite(room: roomNid, membershipEpoch: membershipEpoch)),
            group: NotificationGroup(account: account, room: roomNid, threadRoot: nil), category: .invite, text: text, sound: .standard,
            interruption: .active, destination: NotificationDestination(account: account, target: .room(roomNid)), relevance: .other)
    }

    /// A ring, a call-waiting alert or a missed call of the call whose invite is `invite`.
    package func call(_ kind: CallNotificationKind, room: RoomLabel, roomNid: RoomNid, invite: EventNid, caller: Knowledge<SenderLabel>, callerId: UserId,
                      media: CallMedia) throws(StoreFailure) -> PresentationRequest
    {
        let label = resolved(caller, callerId)
        let text: NotificationText
        let category: NotificationCategory
        let subject: NotificationSubject
        let target: DestinationTarget
        let sound: NotificationSound
        switch kind {
        case .ring:
            text = .incomingCall(room: room, caller: label, media: media)
            category = .ring
            subject = .ring(room: roomNid, invite: invite)
            target = .call(room: roomNid, invite: invite)
            sound = .ring
        case .waiting:
            text = .callWaiting(room: room, caller: label, media: media)
            category = .callWaiting
            subject = .ring(room: roomNid, invite: invite)
            target = .call(room: roomNid, invite: invite)
            sound = .none
        case .missed:
            text = .missedCall(room: room, caller: label, media: media)
            category = .missedCall
            subject = .missedCall(room: roomNid, invite: invite)
            target = .callBack(room: roomNid)
            sound = .none
        case .callFrom:
            text = .incomingCall(room: room, caller: label, media: media)
            category = .missedCall
            subject = .missedCall(room: roomNid, invite: invite)
            target = .callBack(room: roomNid)
            sound = .none
        }
        let shown: NotificationText =
            switch privacy {
            case .full, .senderOnly: text
            case .hidden: .activity(AccountLabel(user: user))
            }
        return PresentationRequest(
            identifier: try identifier(subject), group: NotificationGroup(account: account, room: roomNid, threadRoot: nil), category: category,
            text: shown, sound: sound, interruption: .active, destination: NotificationDestination(account: account, target: target), relevance: .other)
    }

    /// A room's summary generation: silent and passive (PN 1.7.5).
    package func summary(room: RoomLabel, roomNid: RoomNid, generation: Int64, count: SummaryCount) throws(StoreFailure) -> PresentationRequest {
        let text: NotificationText =
            switch privacy {
            case .full, .senderOnly: .summary(room: room, count: count)
            case .hidden: .activity(AccountLabel(user: user))
            }
        return PresentationRequest(
            identifier: try identifier(.summary(room: roomNid, generation: generation)),
            group: NotificationGroup(account: account, room: roomNid, threadRoot: nil), category: .summary, text: text, sound: .none,
            interruption: .passive, destination: NotificationDestination(account: account, target: .room(roomNid)), relevance: .summary)
    }

    /// An alert generation.
    package func alert(key: AlertKey, generation: Int64, roomNid: RoomNid?, text: NotificationText) throws(StoreFailure) -> PresentationRequest {
        let digest = AlertKeyDigest(of: key)
        let category: NotificationCategory
        let target: DestinationTarget
        let sound: NotificationSound
        switch key.kind {
        case .verificationRequest:
            category = Self.verificationCategory(of: text)
            target = .verification(digest)
            sound = .standard
        case .responseNotSent:
            category = .responseNotSent
            target = roomNid.map(DestinationTarget.room) ?? .account
            sound = .none
        case .quarantinedActivity:
            category = .quarantinedActivity
            target = roomNid.map(DestinationTarget.room) ?? .account
            sound = .none
        }
        let shown: NotificationText =
            switch privacy {
            case .full, .senderOnly: text
            case .hidden: .activity(AccountLabel(user: user))
            }
        return PresentationRequest(
            identifier: try identifier(.alert(key.kind, digest: digest, generation: generation)),
            group: NotificationGroup(account: account, room: roomNid, threadRoot: nil), category: category, text: shown, sound: sound,
            interruption: .active, destination: NotificationDestination(account: account, target: target), relevance: .other)
    }

    /// The category of a verification alert with `text`: Verify and Ignore when the request offers a method Fabric
    /// supports, Ignore alone when it offers none (DESIGN 3.27.3).
    static func verificationCategory(of text: NotificationText) -> NotificationCategory {
        guard case .verificationRequest(_, _, supportedMethod: false) = text else {
            return .verificationRequest
        }
        return .verificationRequestUnsupported
    }

    /// The identifier of `subject` in this account's store.
    package func identifier(_ subject: NotificationSubject) throws(StoreFailure) -> NotificationIdentifier {
        try NotificationIdentifier.ledger(account: account, storeTag: storeTag, subject: subject)
    }

    /// The people a message's content mentions by pills, whose names its preview reads (owner report R14).
    package static func mentionedPeople(type: String, content: JSONView?) -> [UserId] {
        guard type == "m.room.message", let content, let message = try? RoomMessageContent(json: content) else {
            return []
        }
        return MentionExtractor.mentions(in: RichContent.document(for: message)).users
    }

    /// The room links an event's effective content shows as pills, in order.
    package static func mentionedRooms(type: String, content: JSONView?) -> [MentionTarget] {
        guard type == "m.room.message", let content, let message = try? RoomMessageContent(json: content) else {
            return []
        }
        return mentionedRooms(in: RichContent.document(for: message))
    }

    /// Room targets in an already parsed message, with each distinct link kept at its first appearance.
    static func mentionedRooms(in document: RichDocument) -> [MentionTarget] {
        var rooms: [MentionTarget] = []
        func visit(_ inlines: [RichInline]) {
            for inline in inlines {
                switch inline {
                case .mention(let target, _, _) where !rooms.contains(target):
                    if case .room = target { rooms.append(target) }
                case .styled(_, let children), .link(_, let children), .colored(_, let children), .spoiler(_, let children): visit(children)
                default: continue
                }
            }
        }
        func visit(_ blocks: [RichBlock]) {
            for block in blocks {
                switch block {
                case .paragraph(let inlines), .heading(_, let inlines): visit(inlines)
                case .quote(let inner): visit(inner)
                case .list(_, let items): items.forEach { visit($0) }
                case .details(let summary, let body):
                    visit(summary)
                    visit(body)
                case .codeBlock, .table, .rule, .maths: continue
                }
            }
        }
        visit(document.blocks)
        return rooms
    }

    /// The preview of an event's effective content (PN 1.7.10 `MessagePreview`), its pills named by `names`.
    /// A poll's question and other event bodies are limited to one line of at most
    /// `PlainProjection.notificationLimit` clusters.
    package func preview(type: String, content: JSONView?, names: any MentionNameLookup = NoMentionNames()) -> MessagePreview {
        switch type {
        case "m.sticker":
            return .media(.sticker)
        case "m.poll.start", "org.matrix.msc3381.poll.start":
            let question =
                (try? content?.member("m.poll").member("question").member("m.text").elements().first?.member("body").string())
                ?? (try? content?.member(JSONKey(type)).member("question").member("body").string()) ?? (try? content?.member("body").string())
            return .poll(PlainProjection.line(of: question ?? "", limit: PlainProjection.notificationLimit))
        case "m.room.message":
            guard let content, let message = try? RoomMessageContent(json: content) else {
                return .hidden
            }
            return preview(of: message, names: names)
        default:
            return (try? content?.member("body").string()).map { .text(PlainProjection.line(of: $0, limit: PlainProjection.notificationLimit)) } ?? .hidden
        }
    }

    /// The preview of a room message.
    func preview(of message: RoomMessageContent, document: RichDocument? = nil, names: any MentionNameLookup) -> MessagePreview {
        let plain = { () -> UserText in
            PlainProjection.text(of: document ?? RichContent.document(for: message), for: .notification(vocabulary), names: names)
        }
        switch message.kind {
        case .text, .notice, .serverNotice, .unknown, .keyVerificationRequest: return .text(plain())
        case .emote: return .emote(plain())
        case .image: return .media(.image)
        case .video: return .media(.video)
        case .audio: return .media(.audio)
        case .location: return .media(.location)
        case .file(let file): return SafeFileName(received: file.filename ?? message.body).map(MessagePreview.file) ?? .media(.image)
        }
    }

    /// The request of a message-like notification.
    private func request(_ subject: MessageSubject, kind: NotificationCategory, text: NotificationText) throws(StoreFailure) -> PresentationRequest {
        let relevance: NotificationRelevanceScore =
            switch (subject.highlight, subject.roomSize) {
            case (.highlight, _): .highlight
            case (.plain, .twoMembers): .twoMemberRoom
            case (.plain, .other): .other
            }
        return PresentationRequest(
            identifier: try identifier(.event(room: subject.roomNid, event: subject.event)),
            group: NotificationGroup(account: account, room: subject.roomNid, threadRoot: subject.threadRoot), category: kind, text: text,
            sound: .none, interruption: .active,
            destination: NotificationDestination(account: account, target: .event(room: subject.roomNid, event: subject.event, threadRoot: subject.threadRoot)),
            relevance: relevance)
    }

    /// A known label, or the user ID while the name is not known.
    private func resolved(_ label: Knowledge<SenderLabel>, _ sender: UserId) -> SenderLabel {
        guard case .known(let known) = label else {
            return .userId(sender)
        }
        return known
    }
}

/// The room event a message-like notification is about.
package struct MessageSubject: Sendable, Equatable {
    /// The room's label.
    package let room: RoomLabel
    /// The room.
    package let roomNid: RoomNid
    /// The event.
    package let event: EventNid
    /// The thread root, for thread notifications (N19).
    package let threadRoot: EventNid?
    /// The sender.
    package let sender: UserId
    /// Whether the decision highlights.
    package let highlight: HighlightTweak
    /// Whether the room is a two-member room.
    package let roomSize: RoomSize

    /// A subject from its parts.
    package init(
        room: RoomLabel, roomNid: RoomNid, event: EventNid, threadRoot: EventNid?, sender: UserId, highlight: HighlightTweak, roomSize: RoomSize
    ) {
        self.room = room
        self.roomNid = roomNid
        self.event = event
        self.threadRoot = threadRoot
        self.sender = sender
        self.highlight = highlight
        self.roomSize = roomSize
    }
}

/// Which call notification to build.
package enum CallNotificationKind: Sendable, Equatable {
    /// A ring with Fabric's ring sound.
    case ring
    /// A silent call-waiting alert.
    case waiting
    /// A missed call.
    case missed
    /// A catch-up invite still inside its lifetime: "Call from" with Call Back (PN 1.9).
    case callFrom
}

/// Whether a message notification offers Reply (DESIGN 3.27.2): only where the account may post the message a reply
/// would send.
package enum ReplyOffer: Sendable, Equatable {
    /// The account may post, or the room's rules are not known yet (a reply the server refuses shows as not sent).
    case offered
    /// The room's power levels refuse the account's messages.
    case notAllowed

    /// The offer for `account` in a room with `levels` and `creators`, where a reply is sent as `type`
    /// (`m.room.encrypted` in an encrypted room): refused only when both are known and the account's power is below the
    /// level the type needs.
    package static func of(
        account: UserId, levels: Knowledge<RoomPowerLevels>, creators: Knowledge<RoomCreators>, sending type: EventType
    ) -> ReplyOffer {
        guard case .known(let levels) = levels, case .known(let creators) = creators else {
            return .offered
        }
        let required = levels.requiredLevel(toSend: type, as: .message)
        return levels.effectivePower(of: account, creators: creators).satisfies(required) ? .offered : .notAllowed
    }
}

/// The names a notification's pills read: the people its message mentions, named as the store holds them.
struct MentionedNames: MentionNameLookup {
    /// The names, by user ID text.
    let people: [String: UserText]
    /// The rooms' pills' words ("#design"), by room ID text.
    var rooms: [String: UserText] = [:]

    /// The name of a person or room the tables hold; anything else is unknown.
    func name(for target: MentionTarget) -> MentionName {
        switch target {
        case .user(let user): people[user.rawValue].map(MentionName.known) ?? .unknown
        case .room(.id(let room), _): rooms[room.rawValue].map(MentionName.known) ?? .unknown
        case .room, .event, .roomNotification: .unknown
        }
    }
}
