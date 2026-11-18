import FabricAccount

/// How the `.action` gate witness treats each `AccountAction` (agent access 17.6): one entry per case, an exhaustive
/// switch, so a new case does not compile until it is classified and the exemption is always a decision, never an
/// omission (AA-T16's system side).
enum AccountActionWitness: Sendable, Equatable {
    /// Every account kind on every supported server has it, so no false state exists: AA-G6 checks true and unknown
    /// only and reports the skipped side by name.
    case universal
    /// An account kind or a server lacks it; `falseBy` makes the fact false.
    case variesByAccount(falseBy: ActionFalsifier)

    /// The classification of `action`: a guest's table (ES 1.4.7) decides which a guest lacks, from a version on or
    /// always, and the account-management policy which a server can withhold (`AccountCapabilities.availability`).
    static func of(_ action: AccountAction) -> AccountActionWitness {
        switch action {
        case .sendText, .reply, .replyInThread, .edit, .location, .joinRoom, .acceptInvite, .joinSuccessor, .preview, .leave, .declineInvite,
            .markRead, .markUnread, .localSearch, .browseDirectory, .viewProfile, .jumpToEvent, .listDevices, .renameDevice, .exportKeys, .importKeys,
            .showOnline, .verifyOtherDevice, .localNotificationSettings, .localSettings:
            .universal
        case .react, .poll, .sticker, .placeCall, .sendInEncryptedRoom, .invite, .removeMember, .ban, .unban, .changeRoomSettings, .removeRoomPhoto,
            .setRoomNickname, .editImagePack, .redact:
            .variesByAccount(falseBy: .guestOnSpecMinimum)
        case .setDisplayName, .removeDisplayName, .changePassword, .editContactAddresses, .signOutEverywhere, .deactivate:
            .variesByAccount(falseBy: .serverRewrite)
        case .setProfilePhoto, .sendAttachment, .report, .startDirectChat, .createRoom, .knock, .forget, .setRoomPhoto, .editRoomAddresses,
            .upgradeRoom, .tagRoom, .setRoomNotificationLevel, .ignoreUser, .serverSearch, .searchDirectory, .searchUsers, .browseSpace, .mutualRooms,
            .thirdPartyLookup, .jumpToDate, .editOtherProfileFields, .removeOtherDevices, .crossSigning, .recoveryAndBackup, .pushers, .integrations,
            .receiptsAndTyping, .linkPreviews, .pushRules, .invitationPermissions, .chooseActivityLines:
            .variesByAccount(falseBy: .guestAccount)
        }
    }
}

/// What makes an action's fact false (agent access 17.6).
enum ActionFalsifier: Sendable, Equatable {
    /// The guest account (`ServerConfiguration.guests`), which lacks the action on every server.
    case guestAccount
    /// The guest account on a server rewritten to the spec's minimum version (`spec-minimum`), below the version from
    /// which a guest has the action.
    case guestOnSpecMinimum
    /// A proxy rewrite of what the server allows (`/capabilities`, the auth metadata), which withholds the action from
    /// every account.
    case serverRewrite
}
