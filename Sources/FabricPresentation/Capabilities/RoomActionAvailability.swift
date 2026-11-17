package import FabricSync

/// The one account and room fact the composer, the message menu, Details and Room Settings share (ES 1.4.7, N03): what
/// the account's capabilities offer in one room, whose encryption decides the type the server receives.
///
/// In an encrypted room every message event goes out as `m.room.encrypted` (EI 1.17), and `guest_access.md` lets a
/// guest send event types other than `m.room.message` only from v1.2, so a guest on an older server is offered no send
/// at all there, text included, while in an unencrypted room its text, replies, edits and location stay offered. While
/// the room's encryption is unknown, an action whose two readings agree follows them and one whose readings differ is
/// `notYetKnown` (DESIGN 3.8.5's rule for facts not yet known, CR-W14-20): the composer and the items that open it
/// stay live and the server decides, as they do while the power levels are unknown. A member's answers never depend on
/// the room.
///
/// ```swift
/// switch capabilities.availability(of: .sendText, in: roomCapabilities.encryption) {
/// case .offered, .notYetKnown: send()
/// case .needsFullAccount: host.explain(.sendInEncryptedRoom)
/// }
/// ```
nonisolated extension AccountCapabilities {
    /// Whether `action` is offered in a room whose encryption is `encryption`, or why not.
    package func availability(of action: AccountAction, in encryption: CapabilityEncryption) -> RoomActionAvailability {
        let plaintext = availability(of: action)
        guard action.sendsRoomEvent else {
            return RoomActionAvailability(plaintext)
        }
        let encrypted = plaintext == .offered ? availability(of: .sendInEncryptedRoom) : plaintext
        switch encryption {
        case .unencrypted: return RoomActionAvailability(plaintext)
        case .encrypted: return RoomActionAvailability(encrypted)
        case .unknown: return plaintext == encrypted ? RoomActionAvailability(plaintext) : .notYetKnown
        }
    }

    /// The action a send in `room`'s encryption needs beyond `action` itself when it is refused there: the encrypted
    /// send for a message send the account is offered in an unencrypted room, else `action`. The explanation sheet
    /// names this one, so a guest learns that the room's encryption, not text itself, needs the newer server.
    package func refusedAction(for action: AccountAction) -> AccountAction {
        action.sendsRoomEvent && availability(of: action) == .offered ? .sendInEncryptedRoom : action
    }
}

/// Whether an action is offered in one room (ES 1.4.7, DESIGN 3.8.5).
nonisolated package enum RoomActionAvailability: Sendable, Equatable {
    /// Offered.
    case offered
    /// Offered only to a full account, or on a newer server; the surface explains it and offers "Create Account…".
    case needsFullAccount
    /// The room's encryption is not known yet and decides the answer: a send queues and the server decides, an action
    /// taken at once is drawn disabled.
    case notYetKnown

    /// The room's answer of an account-wide one. The account-management policy decides no room action, so a server's
    /// refusal never reaches a room; were one to, the action is not offered, as for a guest.
    init(_ availability: ActionAvailability) {
        switch availability {
        case .offered: self = .offered
        case .needsFullAccount, .notOfferedByServer: self = .needsFullAccount
        }
    }
}

nonisolated extension AccountAction {
    /// Whether the action sends a message event into the room, which an encrypted room turns into `m.room.encrypted`:
    /// text, replies, thread replies, edits, location, reactions, polls, stickers, calls and uploads. Redactions are never
    /// encrypted (EI 1.17), and state writes are state events.
    fileprivate var sendsRoomEvent: Bool {
        switch self {
        case .sendText, .reply, .replyInThread, .edit, .location, .react, .poll, .sticker, .placeCall, .sendAttachment: true
        case .redact, .report, .joinRoom, .acceptInvite, .joinSuccessor, .preview, .leave, .declineInvite, .invite, .removeMember, .ban, .unban,
            .startDirectChat, .createRoom, .knock, .forget, .changeRoomSettings, .removeRoomPhoto, .setRoomNickname, .setRoomPhoto,
            .editRoomAddresses, .upgradeRoom,
            .markRead, .markUnread, .tagRoom, .setRoomNotificationLevel, .ignoreUser, .localSearch, .browseDirectory, .viewProfile, .jumpToEvent,
            .serverSearch, .searchDirectory, .searchUsers, .browseSpace, .mutualRooms, .thirdPartyLookup, .jumpToDate, .setDisplayName,
            .removeDisplayName, .listDevices, .renameDevice, .exportKeys, .importKeys, .showOnline, .verifyOtherDevice, .setProfilePhoto,
            .editOtherProfileFields, .removeOtherDevices, .changePassword, .editContactAddresses, .signOutEverywhere, .deactivate, .crossSigning,
            .recoveryAndBackup, .pushers, .integrations, .localNotificationSettings, .localSettings, .receiptsAndTyping, .linkPreviews, .pushRules,
            .invitationPermissions, .chooseActivityLines, .editImagePack, .sendInEncryptedRoom: false
        }
    }
}
