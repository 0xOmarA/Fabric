package import FabricCore
package import FabricJSON
internal import FabricProtocol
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
/// A sender whose name is not known yet is shown by user ID; the notification is never held for a name.
///
/// ```swift
/// let builder = NotificationContentBuilder(account: key, user: me, storeTag: tag, privacy: .full, vocabulary: words)
/// let request = builder.message(room: room, roomNid: nid, event: event, thread: nil, sender: label, content: content, ...)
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

    /// An individual message notification (or its update with the effective content).
    package func message(_ subject: MessageSubject, sender: Knowledge<SenderLabel>, type: String, content: JSONView?) throws(StoreFailure) -> PresentationRequest {
        let text: NotificationText
        switch privacy {
        case .full: text = .message(room: subject.room, sender: resolved(sender, subject.sender), preview: preview(type: type, content: content))
        case .senderOnly: text = .message(room: subject.room, sender: resolved(sender, subject.sender), preview: .hidden)
        case .hidden: text = .activity(AccountLabel(user: user))
        }
        return try request(subject, kind: .message, text: text)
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
            category = .verificationRequest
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

    /// The identifier of `subject` in this account's store.
    package func identifier(_ subject: NotificationSubject) throws(StoreFailure) -> NotificationIdentifier {
        try NotificationIdentifier.ledger(account: account, storeTag: storeTag, subject: subject)
    }

    /// The preview of an event's effective content (PN 1.7.10 `MessagePreview`).
    package func preview(type: String, content: JSONView?) -> MessagePreview {
        switch type {
        case "m.sticker":
            return .media(.sticker)
        case "m.poll.start", "org.matrix.msc3381.poll.start":
            let question =
                (try? content?.member("m.poll").member("question").member("m.text").elements().first?.member("body").string())
                ?? (try? content?.member(JSONKey(type)).member("question").member("body").string()) ?? (try? content?.member("body").string())
            return .poll(UserText(question ?? ""))
        case "m.room.message":
            guard let content, let message = try? RoomMessageContent(json: content) else {
                return .hidden
            }
            return preview(of: message)
        default:
            return (try? content?.member("body").string()).map { .text(UserText($0)) } ?? .hidden
        }
    }

    /// The preview of a room message.
    private func preview(of message: RoomMessageContent) -> MessagePreview {
        let plain = { () -> UserText in
            PlainProjection.text(of: RichContent.document(for: message), for: .notification(vocabulary), names: NoMentionNames())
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
