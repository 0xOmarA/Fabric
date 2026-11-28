package import FabricCore
package import FabricPresentation
package import FabricRuntime
package import FabricSync

/// The sentences ES 1.4.7 gives a guest account: failed joins, token-less reads a server refused, a room that stopped
/// allowing guests, the invite hint and the removal confirmations. Each is chosen by an exhaustive switch over
/// FabricPresentation's typed reason, so a new reason asks for its sentence. English until FabricStrings carries these
/// keys, as `BannerCopy`'s are.
///
/// ```swift
/// Text(GuestCopy.joinFailure(.roomDoesNotAllowGuests))
/// ```
nonisolated package enum GuestCopy {
    /// The button every guest sentence offers.
    package static let createAccount = "Create Account…"
    /// The help text of a disabled Remove Guest Account… while an upgrade attempt or its recovery runs.
    package static let creatingYourAccount = "Creating your account…"
    /// The line of the "Leave conversations" checkbox.
    package static let leaveConversationsLine = "Other people will see that you left."

    /// The sentence of a guest's failed join; `nil` for a failure worded as a member's (`memberRefusal`,
    /// `notGuestSpecific`), which the join's own copy words.
    package static func joinFailure(_ failure: GuestJoinFailure) -> String? {
        switch failure {
        case .roomDoesNotAllowGuests: "This room doesn't allow guests."
        case .unreachableFromGuest(let server): "\(server.rawValue) can't reach this room from a guest account."
        case .memberRefusal, .notGuestSpecific: nil
        }
    }

    /// The sentence of a join the server refused: the guest's when ES 1.4.7 words one, otherwise the member's for the
    /// intent's end (a member's refusal of an invite-only room or a ban included); an account limit says "your server".
    package static func joinRefusal(_ refusal: JoinRefusal) -> String {
        joinRefusal(refusal, server: "")
    }

    /// `joinRefusal(_:)`, an account limit naming `server`, the account's, where the caller knows it.
    package static func joinRefusal(_ refusal: JoinRefusal, server: String) -> String {
        joinFailure(refusal.guest) ?? RoomAdminCopy.failure(RoomAdminFailure(refusal.reason, limit: refusal.limit), server: server)
    }

    /// The line that takes the composer's place in a room the account left (DESIGN C14, ES 1.4.7): the room stopping
    /// guests, another user's removal with its reason, or the member's own leave.
    package static func departureLine(_ line: DepartureLine) -> String {
        switch line.departure {
        case .roomStoppedAllowingGuests:
            return "This room no longer allows guests."
        case .removed(let remover, let reason):
            let name = line.removerName?.revealForDisplay() ?? remover.rawValue
            guard let reason else {
                return "\(name) removed you."
            }
            return "\(name) removed you: \(reason.revealForDisplay())"
        case .left:
            return "You left this conversation."
        }
    }

    /// Whether a departure line offers Create Account… (only the room stopping guests does, ES 1.4.7).
    package static func departureOffersAccount(_ line: DepartureLine) -> Bool {
        switch line.departure {
        case .roomStoppedAllowingGuests: true
        case .left, .removed: false
        }
    }

    /// The explanation sheet's sentence for an action a guest reaches for through a control that is always there (ES
    /// 1.4.7: the Add button, a dropped file, ⌘N, a Settings row), and the help text of a Settings row that needs a full
    /// account. Actions a guest is offered never show it; their sentence only says the action needs a full account.
    package static func needsFullAccount(_ action: AccountAction) -> String {
        switch action {
        case .sendAttachment: "Guest accounts can't send photos or files."
        case .report: "Guest accounts can't report messages, rooms or people."
        case .startDirectChat: "Guest accounts can't start new conversations."
        case .createRoom: "Guest accounts can't create rooms."
        case .knock: "Guest accounts can't ask to join rooms."
        case .forget: "Guest accounts can't forget rooms."
        case .setRoomPhoto: "Guest accounts can't set a room photo."
        case .editRoomAddresses: "Guest accounts can't change a room's addresses or directory listing."
        case .upgradeRoom: "Guest accounts can't upgrade rooms."
        case .tagRoom: "Guest accounts can't mark rooms as favourites or low priority."
        case .setRoomNotificationLevel: "Guest accounts can't change a room's notifications."
        case .ignoreUser: "Guest accounts can't block people."
        case .serverSearch: "Guest accounts can search only the messages on this Mac."
        case .searchDirectory: "Guest accounts can't search the room directory."
        case .searchUsers: "Guest accounts can't search for people."
        case .browseSpace: "Guest accounts can't browse spaces."
        case .mutualRooms: "Guest accounts can't see the rooms you share with someone."
        case .thirdPartyLookup: "Guest accounts can't reach other networks."
        case .jumpToDate: "Guest accounts can't jump to a date."
        case .redact: "Guest accounts can't delete messages on this server."
        case .removeDisplayName: "Guest accounts can't remove their name on this server."
        case .setProfilePhoto: "Guest accounts can't set a profile photo."
        case .editOtherProfileFields: "Guest accounts can set only a name."
        case .removeOtherDevices, .signOutEverywhere: "Guest accounts can't sign out other sessions."
        case .changePassword: "Guest accounts don't have a password."
        case .editContactAddresses: "Guest accounts can't add email addresses or phone numbers."
        case .deactivate: "Guest accounts can't be deactivated. You can remove this guest account instead."
        case .crossSigning: "Guest accounts can't set up an identity other devices can trust."
        case .recoveryAndBackup: "Guest accounts can't back up their keys or set up recovery."
        case .pushers, .pushRules: "Guest accounts can't change notification rules on the server."
        case .integrations: "Guest accounts can't use integrations or widgets."
        case .receiptsAndTyping: "Guest accounts never send read receipts or typing notifications."
        case .linkPreviews: "Guest accounts don't show link previews."
        case .invitationPermissions: "Guest accounts can't block invitations."
        case .chooseActivityLines: "Guest accounts can't choose which activity shows in conversations."
        case .react: "Guest accounts can't react to messages on this server."
        case .poll: "Guest accounts can't create polls on this server."
        case .sticker: "Guest accounts can't send stickers on this server."
        case .placeCall: "Guest accounts can't make calls on this server."
        case .sendInEncryptedRoom: "Guest accounts can't send messages in encrypted conversations on this server."
        case .invite: "Guest accounts can't invite people on this server."
        case .removeMember: "Guest accounts can't remove people or answer requests to join on this server."
        case .ban: "Guest accounts can't ban people on this server."
        case .unban: "Guest accounts can't unban people on this server."
        case .changeRoomSettings: "Guest accounts can't change a room's settings on this server."
        case .removeRoomPhoto: "Guest accounts can't remove a room photo on this server."
        case .setRoomNickname: "Guest accounts can't change their name in one conversation on this server."
        case .editImagePack: "Guest accounts can't change a room's emoji and stickers on this server."
        case .sendText, .reply, .replyInThread, .edit, .location, .joinRoom, .acceptInvite, .joinSuccessor, .preview, .leave, .declineInvite,
            .markRead, .markUnread, .localSearch, .browseDirectory, .viewProfile, .jumpToEvent, .setDisplayName, .listDevices, .renameDevice,
            .exportKeys, .importKeys, .showOnline, .verifyOtherDevice, .localNotificationSettings, .localSettings:
            "This needs a full account."
        }
    }

    /// The title of a guest's question before it keeps guests out of a room.
    package static let stopAllowingGuestsTitle = "Stop Allowing Guests?"
    /// Its body.
    package static let stopAllowingGuestsBody =
        "Everyone using a guest account, including you, will leave this room. You'll need a full account to join it again."
    /// Its destructive button.
    package static let stopAllowingGuestsButton = "Stop Allowing Guests"

    /// The explanation sheet's buttons besides Create Account….
    package static let notNow = "Not Now"

    /// The directory's line when its server refuses a guest's token-less list (ES 1.4.7).
    package static func directoryHidden(_ server: ServerName) -> String {
        "\(server.rawValue) doesn't show its room directory to guests."
    }

    /// The sentence shown in place of a token-less read the server refused; `nil` where the surface shows what it has
    /// instead, without an error (a profile card from the member event, a preview from the listed state reads).
    package static func tokenlessRefusal(_ refusal: GuestTokenlessRefusal) -> String? {
        switch refusal {
        case .directoryHidden(let server): directoryHidden(server)
        case .profileFromMemberEvent, .summaryFromState: nil
        }
    }

    /// The line of a room the guest left because it stopped allowing guests; `nil` for a departure worded as a member's.
    package static func departure(_ departure: RoomDeparture) -> String? {
        switch departure {
        case .roomStoppedAllowingGuests: "This room no longer allows guests."
        case .left, .removed: nil
        }
    }

    /// The invite sheet's hint under someone on another server than the guest's own.
    package static let inviteAcrossServersHint =
        "Invitations from a guest account may not reach people on other servers. A full account can invite them reliably."

    /// The confirmation sentence of a guest's removal on `server` for `user`; `nil` where the member removal applies.
    package static func removal(_ confirmation: GuestRemovalConfirmation, user: UserId, server: ServerName) -> String? {
        switch confirmation {
        case .guest, .endedGuest:
            "This guest account can't be signed into again once it is removed."
        case .interruptedUpgrade:
            "If \(server.rawValue) already created your account, you can still sign in as \(user.rawValue) with the password you chose. Otherwise this guest account can't be signed into again."
        case .oldSession(let account):
            "This removes the old guest session's data from this Mac. Your account \(account.rawValue) is not affected."
        case .unavailable:
            creatingYourAccount
        case .notAGuest:
            nil
        }
    }
}
