package import FabricAPI
package import FabricCore

/// What one account may do (ES 1.4.7): derived from its registry row's access and the server's facts. Every view model
/// that offers an action asks it, so a guest is never offered an action whose request `guest_access.md` does not list.
///
/// A member's capabilities offer everything the server's facts allow (ES 1.4.7, owner decision 15): the account actions
/// the account-management policy decides (the display name and its removal, the profile photo, the password, contact
/// addresses, signing out everywhere, deactivation) follow `AccountManagementPolicy`, and every other action is offered.
/// A guest's follow ES 1.4.7's table, with the entries the module added in a
/// later version offered only on a server that advertises them: every state write (`PUT /rooms/{roomId}/state`, so
/// invites, removals, bans, unbans, every room setting and a name in one room) and every send of an event type other than `m.room.message`
/// (reactions, polls, stickers, calls, and any send in an encrypted room, `m.room.encrypted`) from v1.2
/// (`guest_access.md`: "Guests can now send *any* event type"), removing the display name from v1.16 and redaction
/// through `PUT /send` from v1.18 (EI S13), and what the table offers a guest is then checked against the same policy, so
/// a guest whose server manages `displayname` is not offered the name either. Text, replies, edits and location in an
/// unencrypted room are `m.room.message` and are offered on every version; `availability(of:in:)` answers for one room's
/// encryption. While the facts are not read (`AccountManagementPolicy.unknown`) the policy withholds nothing: the
/// operations ask it again before any request.
///
/// ```swift
/// let capabilities = AccountCapabilities(access: row.access, versions: facts.versions, policy: AccountManagementPolicy(facts))
/// if capabilities.availability(of: .sendAttachment) == .needsFullAccount { showExplanationSheet() }
/// ```
nonisolated package struct AccountCapabilities: Sendable, Equatable {
    /// The account's access: a full account, a guest, or a code a newer build wrote.
    package let access: AccountAccess
    /// The versions the server advertises, as the stored facts know them.
    package let versions: Knowledge<SupportedVersions>
    /// What the server lets the user do with their own account, from the same stored facts.
    package let policy: AccountManagementPolicy

    /// The capabilities of an account of `access` on a server advertising `versions`, whose account actions follow
    /// `policy`.
    /// `policy`.
    package init(access: AccountAccess, versions: Knowledge<SupportedVersions>, policy: AccountManagementPolicy) {
        self.access = access
        self.versions = versions
        self.policy = policy
    }

    /// The capabilities of an account of `access` on a server advertising `versions` whose account-management facts
    /// were not read: the policy withholds nothing until they are (the views of a single fact, and their tests).
    package init(access: AccountAccess, versions: Knowledge<SupportedVersions>) {
        self.init(access: access, versions: versions, policy: .unknown)
    }

    /// The capabilities of a full account whose server's versions are not known yet: everything is offered, as for
    /// any member (the window's models before the account's surface is read, and every member account).
    package static let member = AccountCapabilities(access: .member, versions: .unknown(.notYetLoaded))

    /// The token access these capabilities are for: a code this build does not know is a guest's (EI 1.36).
    package var tokenAccess: TokenAccess {
        access.tokenAccess
    }

    /// Whether `action` is offered, or why not: a guest's table first, then what the server allows.
    package func availability(of action: AccountAction) -> ActionAvailability {
        switch access {
        case .member:
            return serverAvailability(of: action)
        case .guest, .unknown:
            guard case .offered = guestAvailability(of: action) else {
                return .needsFullAccount
            }
            return serverAvailability(of: action)
        }
    }

    /// What the account-management policy says of `action`; an action it does not decide is offered.
    private func serverAvailability(of action: AccountAction) -> ActionAvailability {
        switch action {
        case .setDisplayName: Self.edit(policy.profileField(ProfileKey.displayName))
        case .removeDisplayName: Self.removal(policy.profileField(ProfileKey.displayName))
        case .setProfilePhoto: Self.edit(policy.profileField(ProfileKey.avatarURL))
        case .changePassword: Self.route(policy.passwordChange)
        case .editContactAddresses: Self.route(policy.contactChanges)
        case .signOutEverywhere: Self.route(policy.signOutEverywhere)
        case .deactivate: Self.route(policy.deactivation)
        default: .offered
        }
    }

    /// Setting a field: offered unless the server manages it.
    private static func edit(_ field: FieldEditability) -> ActionAvailability {
        switch field {
        case .editable, .unknown: .offered
        case .managedByServer(let refusal): .notOfferedByServer(refusal)
        }
    }

    /// Removing a field: offered only where the field is editable and the server has removal (v1.16).
    private static func removal(_ field: FieldEditability) -> ActionAvailability {
        switch field {
        case .editable(.offered), .unknown: .offered
        case .editable(.notOffered): .notOfferedByServer(.specVersion(AccountManagementPolicy.profileFieldsVersion))
        case .managedByServer(let refusal): .notOfferedByServer(refusal)
        }
    }

    /// A native account action: offered when the server lets Fabric send it; an OAuth server's page or a capability the
    /// server withholds leaves the native control out.
    private static func route(_ route: AccountActionRoute) -> ActionAvailability {
        switch route {
        case .native, .unknown: .offered
        case .unavailable(let refusal): .notOfferedByServer(refusal)
        case .accountManagement: .notOfferedByServer(.accountManagementPage)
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
    /// The account's server does not let Fabric do it (owner decision 15): it manages the field, withholds the
    /// capability, or the action belongs on its account-management page. The control is not shown.
    case notOfferedByServer(ServerRefusal)
}

/// Every action a view model offers, one case per entry of ES 1.4.7's table.
nonisolated package enum AccountAction: Sendable, Hashable, CaseIterable {
    /// A text message.
    case sendText
    /// A reply.
    case reply
    /// A thread reply.
    case replyInThread
    /// A reaction (`m.reaction`, v1.2 for a guest).
    case react
    /// An edit.
    case edit
    /// A poll (`m.poll.start`, v1.2 for a guest).
    case poll
    /// A location.
    case location
    /// A sticker from a room pack (`m.sticker`, v1.2 for a guest).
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
    /// Inviting someone, and accepting someone's request to join (through the member state write for a guest, v1.2).
    case invite
    /// Removing a member, declining someone's request to join and cancelling an invitation (the member state write for a
    /// guest, v1.2).
    case removeMember
    /// Banning a member (the member state write for a guest, v1.2).
    case ban
    /// Unbanning a member (the member state write for a guest, v1.2).
    case unban
    /// New Message and starting a direct chat.
    case startDirectChat
    /// New Room.
    case createRoom
    /// Asking to join (knock).
    case knock
    /// Forgetting a room.
    case forget
    /// Room name, topic, join rules, history visibility, guest access, encryption, pins, power levels and roles, the
    /// server ACL and the policy server: each a state write (`PUT /rooms/{roomId}/state`).
    case changeRoomSettings
    /// Removing the room photo (a state write without an upload, v1.2 for a guest).
    case removeRoomPhoto
    /// A name in one room only (`/myroomnick`): the own `m.room.member` event sent again with a new `displayname`, a
    /// state write (`PUT /rooms/{roomId}/state`, v1.2 for a guest).
    case setRoomNickname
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
    /// Calls in two-member rooms, without a relay (`m.call.*` events, v1.2 for a guest).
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
    /// Which activity lines show, in Settings and per conversation: the account's `app.fabric.activity_lines` account
    /// data (DESIGN 3.8.8), which a guest's token cannot write.
    case chooseActivityLines
    /// Removing or renaming a room pack's emoji and stickers, an edit that adds no image (a state write; an edit that adds
    /// an image is an upload, `sendAttachment`).
    case editImagePack
    /// Any message event in an encrypted room, text included: the server receives `m.room.encrypted`, which a guest may
    /// send only from v1.2 (`availability(of:in:)` applies it to the room's sends).
    case sendInEncryptedRoom

    /// A guest's rule for the action (ES 1.4.7).
    fileprivate var guestRule: GuestActionRule {
        switch self {
        case .sendText, .reply, .replyInThread, .edit, .location, .joinRoom, .acceptInvite, .joinSuccessor, .preview, .leave, .declineInvite,
            .markRead, .markUnread, .localSearch, .browseDirectory, .viewProfile, .jumpToEvent, .setDisplayName, .listDevices, .renameDevice,
            .exportKeys, .importKeys, .showOnline, .verifyOtherDevice, .localNotificationSettings, .localSettings:
            .offered
        case .react, .poll, .sticker, .placeCall, .sendInEncryptedRoom, .invite, .removeMember, .ban, .unban, .changeRoomSettings,
            .removeRoomPhoto, .setRoomNickname, .editImagePack:
            .fromVersion(MatrixVersion(major: 1, minor: 2))
        case .redact:
            .fromVersion(MatrixVersion(major: 1, minor: 18))
        case .removeDisplayName:
            .fromVersion(MatrixVersion(major: 1, minor: 16))
        case .sendAttachment, .report, .startDirectChat, .createRoom, .knock, .forget, .setRoomPhoto, .editRoomAddresses, .upgradeRoom, .tagRoom,
            .setRoomNotificationLevel, .ignoreUser, .serverSearch, .searchDirectory, .searchUsers, .browseSpace, .mutualRooms, .thirdPartyLookup,
            .jumpToDate, .setProfilePhoto, .editOtherProfileFields, .removeOtherDevices, .changePassword, .editContactAddresses,
            .signOutEverywhere, .deactivate, .crossSigning, .recoveryAndBackup, .pushers, .integrations, .receiptsAndTyping, .linkPreviews,
            .pushRules, .invitationPermissions, .chooseActivityLines:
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
