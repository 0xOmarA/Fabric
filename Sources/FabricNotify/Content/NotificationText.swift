package import FabricCore
package import FabricSync
package import FabricVoIP

/// The text of a notification, typed so that user content is only ever an argument (PN 1.7.10; C98, C104).
///
/// The reconciler renders it with `FabricStrings` tables in the one bundle; every key has a base-language
/// fallback, so a broken translation can never suppress a notification. Nothing the privacy level hides is
/// stored: `NotificationContentBuilder` applies the level before it builds the text.
package enum NotificationText: Sendable, Equatable {
    /// A message: room label, sender label, preview.
    case message(room: RoomLabel, sender: SenderLabel, preview: MessagePreview)
    /// A message whose session another user's cross-signed device created (a bridge): room label, the claimed sender,
    /// the session's owner the warning names, and the preview (`hidden` at privacy `senderOnly`); CR-W7-22.
    case messageViaOtherUsersDevice(room: RoomLabel, sender: SenderLabel, owner: SessionOwner, preview: MessagePreview)
    /// A message from a device its owner has not cross-signed: room label and claimed sender, never any preview, so
    /// nothing of the message is stored (owner decision 16, answer 5; CR-W7-22).
    case messageFromUnverifiedDevice(room: RoomLabel, sender: SenderLabel)
    /// A message that arrived in clear in a room this Mac knows to be encrypted (`ClearArrival`): room label, the claimed
    /// sender, and the preview (`hidden` at privacy `senderOnly`); the body says "Not encrypted" first. Stored from
    /// `notify` version 3.
    case messageNotEncrypted(room: RoomLabel, sender: SenderLabel, preview: MessagePreview)
    /// A placeholder for an undecryptable message.
    case newMessage(room: RoomLabel, sender: SenderLabel)
    /// An invite, built from stripped state.
    case invite(room: RoomLabel, inviter: SenderLabel)
    /// An incoming call.
    case incomingCall(room: RoomLabel, caller: SenderLabel, media: CallMedia)
    /// An incoming call while another call is active.
    case callWaiting(room: RoomLabel, caller: SenderLabel, media: CallMedia)
    /// A missed call.
    case missedCall(room: RoomLabel, caller: SenderLabel, media: CallMedia)
    /// A call type Fabric cannot answer (MatrixRTC).
    case unsupportedCall(room: RoomLabel, caller: SenderLabel)
    /// A room summary.
    case summary(room: RoomLabel, count: SummaryCount)
    /// Content withheld by the privacy setting.
    case activity(AccountLabel)
    /// Another own device (or a user in a room) asks to verify (PN 1.7.3, EI 1.24); `supportedMethod` is false when the
    /// request offers no method Fabric supports, which W14.14's `verificationRequestUnsupported` category posts with
    /// Ignore only (PN 1.7.10, CR-W14-23).
    case verificationRequest(account: AccountLabel, requester: VerificationRequester, supportedMethod: Bool)
    /// A message sent from a notification reply could not be sent and waits in the app.
    case responseNotSent(room: RoomLabel, reason: NotSentReason)
    /// New activity in a room whose latest batch Fabric could not process (repair running).
    case quarantinedActivity(room: RoomLabel)
}

/// What a message notification shows of the content.
package enum MessagePreview: Sendable, Equatable {
    /// Plain-text projection of the effective content (fallback stripped, spoilers hidden, mentions resolved,
    /// truncated by grapheme clusters, ES 1.7.5).
    case text(UserText)
    /// An emote, shown with the sender.
    case emote(UserText)
    /// An image, video, audio message, sticker or location (no media is fetched).
    case media(MediaKind)
    /// A file with a sanitised leaf name.
    case file(SafeFileName)
    /// A poll question.
    case poll(UserText)
    /// No content (privacy `senderOnly`).
    case hidden
}

/// The media a preview names.
package enum MediaKind: String, Sendable, Equatable, CaseIterable {
    /// `m.image`.
    case image
    /// `m.video`.
    case video
    /// `m.audio`.
    case audio
    /// `m.sticker`.
    case sticker
    /// `m.location`.
    case location
}

/// A file's leaf name with path separators, control characters and bidirectional overrides removed, at most
/// 120 grapheme clusters.
package struct SafeFileName: Sendable, Equatable {
    /// The sanitised name.
    package let name: UserText

    /// Sanitises a received file name; an empty result keeps no name.
    package init?(received: String) {
        let leaf = received.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let cleaned = String(String.UnicodeScalarView(leaf.unicodeScalars.filter(Self.isAllowed)))
        let trimmed = String(cleaned.prefix(120))
        guard !trimmed.isEmpty else {
            return nil
        }
        name = UserText(trimmed)
    }

    /// A name already sanitised (decoded from a sealed payload).
    init(sanitised: UserText) {
        name = sanitised
    }

    /// Whether a scalar may stay: no controls, no bidirectional embedding, override or isolate controls.
    private static func isAllowed(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        let bidi: ClosedRange<UInt32> = 0x202A...0x202E
        let isolates: ClosedRange<UInt32> = 0x2066...0x2069
        return scalar.properties.generalCategory != .control && !bidi.contains(value) && !isolates.contains(value)
            && value != 0x200E && value != 0x200F
    }
}

/// A room's label: its display name before localisation (DC 10.2), localised by the reconciler.
package struct RoomLabel: Sendable, Equatable {
    /// The display name.
    package let name: RoomDisplayName

    /// A label of `name`.
    package init(_ name: RoomDisplayName) {
        self.name = name
    }
}

/// A sender's label: the disambiguated display name, or the full user ID while the name is not known (PN 1.7.10:
/// a notification is never held for a name).
package enum SenderLabel: Sendable, Equatable {
    /// The disambiguated display name.
    case name(UserText)
    /// The user ID, wrapped in FSI/PDI by the renderer like any name.
    case userId(UserId)
}

/// The account a notification belongs to, for texts that name no room.
package struct AccountLabel: Sendable, Equatable {
    /// The account's user.
    package let user: UserId

    /// A label of `user`.
    package init(user: UserId) {
        self.user = user
    }
}

/// The numbers a summary shows (PN 1.7.5 "Summary").
package struct SummaryCount: Sendable, Equatable {
    /// New messages counted in the generation.
    package let messages: Int
    /// Of which mentions (highlights).
    package let mentions: Int
    /// Whether an unfilled gap may hold more ("More messages").
    package let more: MoreMessages

    /// A count from its parts.
    package init(messages: Int, mentions: Int, more: MoreMessages) {
        self.messages = messages
        self.mentions = mentions
        self.more = more
    }
}

/// Who asks to verify.
package enum VerificationRequester: Sendable, Equatable {
    /// Another device of the user.
    case ownDevice(DeviceId)
    /// A user in a room.
    case user(SenderLabel)
}

/// Why a reply typed into a notification waits in the app.
package enum NotSentReason: String, Sendable, Equatable, CaseIterable {
    /// The send policy blocked it (an unverified or changed identity).
    case blockedByPolicy
    /// The server asked for interactive authentication.
    case interactiveAuthRequired
    /// The session ended.
    case signedOut
    /// The send failed.
    case failed
    /// A guest's Accept the server refused because the room does not allow guests (PN 1.3.7, ES 1.4.7): the body is
    /// "This room doesn't allow guests." and the invite stays, so Decline still works.
    case guestsNotAllowed
}
