package import FabricAPI
package import FabricAccount
package import FabricCore

/// What one account may do (ES 1.4.7): derived from its registry row's access and the server's facts. Every view model
/// that offers an action asks it, so a guest is never offered an action whose request `guest_access.md` does not list.
///
/// A member's capabilities offer every action; a guest's follow ES 1.4.7's table, with the entries the module added in a
/// later version (removing the display name in v1.16) and redaction through `PUT /send` (v1.18, EI S13) offered only on a
/// server that advertises them.
///
/// ```swift
/// let capabilities = AccountCapabilities(access: row.access, versions: facts.versions)
/// if capabilities.availability(of: .sendAttachment) == .needsFullAccount { showExplanationSheet() }
/// ```
nonisolated package struct AccountCapabilities: Sendable, Equatable {
    /// The account's access.
    private let access: AccountAccess
    /// The versions the server advertises, as the stored facts know them.
    package let versions: Knowledge<SupportedVersions>

    /// The capabilities of an account of `access` on a server advertising `versions`.
    package init(access: AccountAccess, versions: Knowledge<SupportedVersions>) {
        self.access = access
        self.versions = versions
    }

    /// The capabilities of a full account whose server's versions are not known yet: everything is offered, as for
    /// any member (the window's models before the account's surface is read, and every member account).
    package static let member = AccountCapabilities(access: .member, versions: .unknown(.notYetLoaded))

    /// The token access these capabilities are for: a code this build does not know is a guest's (EI 1.36).
    package var tokenAccess: TokenAccess {
        access.tokenAccess
    }

    /// Whether `action` is offered, or why not.
    package func availability(of action: AccountAction) -> ActionAvailability {
        switch access {
        case .member: return .offered
        case .guest, .unknown: return guestAvailability(of: action)
        }
    }

    /// A guest's availability (ES 1.4.7's table).
    private func guestAvailability(of action: AccountAction) -> ActionAvailability {
        switch action.guestRule {
        case .offered: return .offered
        case .needsFullAccount: return .needsFullAccount
        case .fromVersion(let version):
            guard case .known(let supported) = versions, supported.advertises(atLeast: version) else {
                return .needsFullAccount
            }
            return .offered
        }
    }
}

/// Why an action is or is not offered (ES 1.4.7).
nonisolated package enum ActionAvailability: Sendable, Equatable {
    /// Offered.
    case offered
    /// Offered only to a full account; the surface explains it and offers "Create Account…".
    case needsFullAccount
}

/// Every action a view model offers, one case per entry of ES 1.4.7's table.
nonisolated package enum AccountAction: Sendable, Hashable, CaseIterable {
    /// A text message.
    case sendText
    /// A reply.
    case reply
    /// A thread reply.
    case replyInThread
    /// A reaction.
    case react
    /// An edit.
    case edit
    /// A poll.
    case poll
    /// A location.
    case location
    /// A sticker from a room pack.
    case sticker
    /// Redaction (`PUT /send` with `m.room.redaction` for a guest, v1.18).
    case redact
    /// Photos, files, voice messages and every other upload.
    case sendAttachment
    /// Reporting content.
    case report
    /// Joining a room from a link, an alias, a preview or the directory.
    case joinRoom
    /// Accepting an invite.
    case acceptInvite
    /// Joining the room that replaced an upgraded one.
    case joinSuccessor
    /// Previews and peeking of world-readable rooms.
    case preview
    /// Leaving a room.
    case leave
    /// Declining an invite.
    case declineInvite
    /// Inviting someone (through the member state write for a guest).
    case invite
    /// Removing a member.
    case removeMember
    /// Banning a member.
    case ban
    /// Unbanning a member.
    case unban
    /// New Message and starting a direct chat.
    case startDirectChat
    /// New Room.
    case createRoom
    /// Asking to join (knock).
    case knock
    /// Forgetting a room.
    case forget
    /// Room name, topic, join rules, history visibility, guest access, encryption, pins and power levels.
    case changeRoomSettings
    /// Removing the room photo (a state write without an upload).
    case removeRoomPhoto
    /// Setting a room photo (an upload).
    case setRoomPhoto
    /// Addresses and directory visibility.
    case editRoomAddresses
    /// Room upgrade.
    case upgradeRoom
    /// Mark as read.
    case markRead
    /// Mark as unread.
    case markUnread
    /// Favourites and low priority.
    case tagRoom
    /// Per-room notification levels.
    case setRoomNotificationLevel
    /// Blocking people.
    case ignoreUser
    /// Local search.
    case localSearch
    /// The public directory list.
    case browseDirectory
    /// People's profiles.
    case viewProfile
    /// Jump to an event.
    case jumpToEvent
    /// Server search.
    case serverSearch
    /// Directory search terms.
    case searchDirectory
    /// The user directory.
    case searchUsers
    /// Space browsing.
    case browseSpace
    /// Mutual rooms.
    case mutualRooms
    /// Third-party networks.
    case thirdPartyLookup
    /// Jump to a date.
    case jumpToDate
    /// Calls in two-member rooms, without a relay.
    case placeCall
    /// Setting the display name.
    case setDisplayName
    /// Removing the display name (v1.16 for a guest).
    case removeDisplayName
    /// The device list.
    case listDevices
    /// Renaming this Mac.
    case renameDevice
    /// Key export.
    case exportKeys
    /// Key import.
    case importKeys
    /// "Show when I'm online" (`set_presence` on `/sync`).
    case showOnline
    /// Verifying another person's device by comparing emoji.
    case verifyOtherDevice
    /// Profile photo.
    case setProfilePhoto
    /// Other profile fields.
    case editOtherProfileFields
    /// Removing other devices.
    case removeOtherDevices
    /// Password.
    case changePassword
    /// Contact addresses.
    case editContactAddresses
    /// Signing out everywhere.
    case signOutEverywhere
    /// Deactivation.
    case deactivate
    /// Cross-signing.
    case crossSigning
    /// Recovery and key backup.
    case recoveryAndBackup
    /// Pushers.
    case pushers
    /// Integrations and widgets (OpenID).
    case integrations
    /// "Notifications on this Mac", notification privacy, background delivery.
    case localNotificationSettings
    /// Appearance, media and storage settings.
    case localSettings
    /// Read receipts and typing notifications.
    case receiptsAndTyping
    /// Link previews.
    case linkPreviews
    /// Keywords and every push-rule choice.
    case pushRules
    /// Invitation permissions.
    case invitationPermissions

    /// A guest's rule for the action (ES 1.4.7).
    fileprivate var guestRule: GuestActionRule {
        switch self {
        case .sendText, .reply, .replyInThread, .react, .edit, .poll, .location, .sticker, .joinRoom, .acceptInvite, .joinSuccessor, .preview,
            .leave, .declineInvite, .invite, .removeMember, .ban, .unban, .changeRoomSettings, .removeRoomPhoto, .markRead, .markUnread,
            .localSearch, .browseDirectory, .viewProfile, .jumpToEvent, .placeCall, .setDisplayName, .listDevices, .renameDevice, .exportKeys,
            .importKeys, .showOnline, .verifyOtherDevice, .localNotificationSettings, .localSettings:
            .offered
        case .redact:
            .fromVersion(MatrixVersion(major: 1, minor: 18))
        case .removeDisplayName:
            .fromVersion(MatrixVersion(major: 1, minor: 16))
        case .sendAttachment, .report, .startDirectChat, .createRoom, .knock, .forget, .setRoomPhoto, .editRoomAddresses, .upgradeRoom, .tagRoom,
            .setRoomNotificationLevel, .ignoreUser, .serverSearch, .searchDirectory, .searchUsers, .browseSpace, .mutualRooms, .thirdPartyLookup,
            .jumpToDate, .setProfilePhoto, .editOtherProfileFields, .removeOtherDevices, .changePassword, .editContactAddresses,
            .signOutEverywhere, .deactivate, .crossSigning, .recoveryAndBackup, .pushers, .integrations, .receiptsAndTyping, .linkPreviews,
            .pushRules, .invitationPermissions:
            .needsFullAccount
        }
    }
}

/// How a guest gets an action.
nonisolated private enum GuestActionRule {
    /// Offered.
    case offered
    /// Only to a full account.
    case needsFullAccount
    /// Offered on a server advertising this version or a later one.
    case fromVersion(MatrixVersion)
}
