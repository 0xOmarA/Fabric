internal import FabricStrings
internal import Foundation

/// The words of revision 3's room forms (DESIGN.md 3.15 to 3.18): New Message, New Group or Room, Add People, Browse
/// Public Rooms, the space browser, the room preview, the join sheets and the Settings tab. Captions carry no closing
/// period, as [C60]'s do.
///
/// ```swift
/// FormsCopy.step(2, of: 3)    // "Step 2 of 3"
/// ```
nonisolated package enum FormsCopy {
    /// A sheet's Save Changes while another save of the room's settings still runs: the sheet keeps what was typed.
    package static let anotherSaveRuns = "Another change to this room is still being saved. Save again in a moment."

    /// The slow read of one named administration section.
    package static func adminReading(_ title: String) -> String { "Reading \(title.lowercased())…" }
    /// A read that confirms the section has no content.
    package static let adminSectionEmpty = "Nothing to show here."
    /// A supported administration section that could not be read.
    package static let adminSectionUnavailable = "Fabric couldn't read these settings."

    /// The row's tone stays neutral while an unban waits for membership to change.
    package static let unbanPending = "Unbanning…"
    /// The line of a blocked server whose unblock waits for the server (C-207).
    package static let unblockPending = "Unblocking…"
    /// Upgrade Conversation's line while a confirmed upgrade waits for the server (C-208).
    package static let upgradePending = "Upgrading… The conversation moves to its new version once the server answers."
    /// The Banned People footer while the next page waits.
    package static let moreBansPending = "Loading more…"
    /// The Banned People footer if its existing cursor could not be read.
    package static let moreBansUnavailable = "Fabric couldn’t load more banned people."

    /// The member-only field looks up names and Matrix IDs.
    package static let findRoleMember = "Find a room member"
    /// The eligible roster is being read for this field.
    package static let readingRoleMembers = "Looking for eligible members…"
    /// The known roster has no match for the typed text.
    package static let noEligibleRoleMember = "No eligible room members match."
    /// A room's roster could not be read.
    package static let roleMemberReadFailed = "Fabric couldn’t read the room members."

    /// The policy presenting the starting role of a member.
    package static let permissionDefaultRole = "Default Role"
    /// The grouped event permissions for the room’s name and picture.
    package static let permissionNameAndPhoto = "Change Name and Photo"
    /// The grouped policy's role when its two event thresholds differ.
    package static let mixedPermission = "Mixed"
    /// The overview's first edit question.
    package static let permissionPickerHelp = "Choose a permission to change."
    /// Names both thresholds under a mixed policy.
    package static func permissionNameAndPhotoDetail(name: String, photo: String) -> String {
        "Name: \(name). Photo: \(photo)."
    }

    /// While the requested listing is being written and checked against the server's answer.
    package static func changingDirectoryVisibility(_ listed: Bool) -> String {
        listed ? "Listing this conversation…" : "Removing this conversation from the directory…"
    }

    /// The first directory listing read failed.
    package static let listingReadFailed = "Fabric couldn't read this conversation's directory visibility."
    /// The listing is being read again from its server.
    package static let listingReading = "Reading directory visibility…"

    /// The request ended but the latest listing could not be read.
    package static let listingReadBackFailed = "Fabric couldn't confirm the latest directory visibility."

    /// The close ×'s label.
    package static let close = "Close"
    /// Cancel.
    package static let cancel = "Cancel"
    /// Next.
    package static let next = "Next"
    /// Back.
    package static let back = "Back"
    /// Create.
    package static let create = "Create"
    /// Create's label while the room is created.
    package static let creatingLabel = "Creating…"
    /// The submitted room has an empty invitee list.
    package static let noInviteesSubmitted = "No one will be invited."
    /// Done.
    package static let done = "Done"
    /// Add.
    package static let add = "Add"
    /// Save Changes.
    package static let saveChanges = "Save Changes"
    /// Save, Slack's word on its topic dialog.
    package static let save = "Save"
    /// The topic dialog's title.
    package static let editTopic = "Edit topic"
    /// The help under the topic dialog's field, Slack's words, with the conversation's name set apart to draw bold.
    package static func topicHelp(name: String) -> (before: String, name: String, after: String) {
        ("Let people know what ", "#" + name, " is focused on right now (ex. a project milestone). Topics are always visible in the header.")
    }

    /// A permission menu choice that opens an integer field.
    package static let customLevelOption = "Custom…"
    /// The question title and accessible name of a custom permission field.
    package static let customLevelTitle = "Custom Level"
    /// Why the confirmed level cannot be written again as a change.
    package static let customLevelUnchanged = "Enter a different level to make a change."
    /// Why a well-formed level cannot change this room or person.
    package static let customLevelNotAllowed = "Your role does not allow this level."
    /// The inclusive bounds of the permission field.
    package static func customLevelBounds(_ range: ClosedRange<Int64>) -> String {
        "Enter a whole number from \(range.lowerBound) to \(range.upperBound)."
    }

    /// Shown while the selected room setting is written.
    package static let savingSettings = "Saving changes…"
    /// Try Again.
    package static let tryAgain = "Try Again"
    /// The button that opens an account limit's page (DESIGN 3.21.3), the words the transcript's fixes use.
    package static var learnMore: String { L10n.timelineFixLearnMore() }
    /// Edit.
    package static let edit = "Edit"
    /// The Permissions card's action, its last row, as every administration card puts its actions in its rows (N28L-28).
    package static let editPermissions = "Edit Permissions…"
    /// Join.
    package static let join = "Join"
    /// Ask to Join.
    package static let askToJoin = "Ask to Join"
    /// View.
    package static let view = "View"

    /// A sheet's step, "Step 2 of 3".
    package static func step(_ step: Int, of count: Int) -> String {
        "Step \(step) of \(count)"
    }

    // MARK: New Group or Room (3.17.2)

    /// The create sheet's title.
    package static let newGroupTitle = "New Group or Room"
    /// The create sheet's title in space mode.
    package static let createSpaceTitle = "Create Space"
    /// The name field's label.
    package static let nameLabel = "Name"
    /// The name field's placeholder.
    package static let namePlaceholder = "e.g. Design Review"
    /// The name field's placeholder in space mode.
    package static let spaceNamePlaceholder = "e.g. Fabric Design"
    /// The help line under the name field, as Slack's under its channel name (`channel-management/005`).
    package static let nameHelp = "Groups and rooms are where conversations happen around a topic. Use a name that is easy to find and understand."
    /// The help line under the name field in space mode.
    package static let spaceNameHelp = "Spaces gather groups and rooms around a team or a subject. Use a name that is easy to find and understand."
    /// The topic field's label.
    package static let topicLabel = "Topic"
    /// The topic field's placeholder.
    package static let topicPlaceholder = "What it's about (optional)"
    /// The join-rule list's label.
    package static let whoCanJoin = "Who can join"
    /// The join rule question in the room creation dialog, Slack's word.
    package static let visibility = "Visibility"
    /// The encryption row's title.
    package static let encryptionTitle = "End-to-end encryption"
    /// The encryption row's line.
    package static let encryptionLine = "Can't be turned off later."
    /// The people field's label.
    package static let peopleLabel = "People"
    /// The people field's placeholder: names and Matrix IDs, the input New Group or Room and Add People act on (an email
    /// address joins it with the identity server's lookups, 3.17.4).
    package static let peoplePlaceholder = "Name or Matrix ID"
    /// The address field's label, shown with Anyone.
    package static let addressLabel = "Address"
    /// The address field's placeholder.
    package static let addressFieldPlaceholder = "e.g. design-review"
    /// The weather line's button that returns to the address field after the server refused the address.
    package static let changeAddress = "Change Address"

    /// The full address under the address field, "#design-review:example.org"; the local part alone while the server is
    /// not known.
    package static func fullAddress(_ local: String, server: String) -> String {
        server.isEmpty ? "#\(local)" : "#\(local):\(server)"
    }

    /// The line under a list holding an asking rule.
    package static let requestsLine = "Requests to join appear in the member list. People who can invite choose who joins."

    /// The add-to-space switch's title.
    package static func addToSpace(_ space: String) -> String {
        "Add to \(space)"
    }

    /// The add-to-space switch's line.
    package static func addToSpaceLine(_ space: String) -> String {
        "Members of \(space) will find it when they browse the space."
    }

    /// A ticked co-creator's chip.
    package static func coCreatorChip(_ name: String) -> String {
        "\(name) (Co-creator)"
    }

    /// The chip menu's Remove (3.17.1).
    package static let removeChip = "Remove"
    /// The chip menu's Copy User ID (3.17.1).
    package static let copyUserID = "Copy User ID"
    /// The chip menu's checkable Co-creator item (3.17.2).
    package static let coCreator = "Co-creator"
    /// The help of a grey chip, text that finds no one (3.17.1).
    package static let noOneWithThisID = "No one with this ID"
    /// The line under step 3's field once someone is ticked as a co-creator (3.17.2).
    package static let coCreatorsLine = "Co-creators have full control of the conversation, like you, and can't be demoted."

    /// A ticked co-creator's chip, read by VoiceOver.
    package static func coCreatorAccessibility(_ name: String) -> String {
        "\(name), co-creator"
    }

    /// The label of a join rule (3.17.2's table), naming `space` for the space-naming rules.
    package static func joinRuleLabel(_ rule: FormJoinRule, space: String?) -> String {
        switch rule {
        case .invite: "Only invited people"
        case .restricted: space.map { "People in \($0)" } ?? "People in a space"
        case .knock: "People who ask to join"
        case .knockRestricted: space.map { "People in \($0) or who ask to join" } ?? "People in a space or who ask to join"
        case .public: "Anyone"
        }
    }

    /// The line under a join rule (3.17.2's table).
    package static func joinRuleLine(_ rule: FormJoinRule, space: String?, moreSpaces: Bool = false) -> String {
        switch rule {
        case .invite: "People join when someone invites them."
        case .restricted:
            moreSpaces ? "Members of the selected spaces can join without an invitation." :
                space.map { "Members of \($0) can join without an invitation." } ?? "Members of the space can join without an invitation."
        case .knock: "Anyone can ask to join."
        case .knockRestricted:
            moreSpaces ? "Members of the selected spaces can join. Anyone else can ask." :
                space.map { "Members of \($0) can join. Anyone else can ask." } ?? "Members of the space can join. Anyone else can ask."
        case .public: "Anyone who finds it can join."
        }
    }

    /// The first allowed space and, when more were chosen, the remaining count.
    package static func allowedSpaces(_ names: [String]) -> String? {
        guard let first = names.first else { return nil }
        return names.count == 1 ? first : "\(first) and \(names.count - 1) More"
    }

    /// The scoped fallback on a server that cannot create a room with a space rule.
    package static func spaceRuleUnavailable(_ server: String, space: String) -> String {
        let server = server.isEmpty ? "This server" : server
        return "\(server) can't create conversations that only members of \(space) can join."
    }

    /// The action beside the allow list.
    package static let addAllowedSpace = "Add a space"

    /// The action on one selected space.
    package static func removeAllowedSpace(_ name: String) -> String { "Remove \(name)" }

    // MARK: Add People (3.17.3)

    /// The Add People title before the room's glyph and name.
    package static let addPeopleTo = "Add people to"
    /// Invited.
    package static let invited = "Invited"
    /// The active person's result while its invitation is submitted.
    package static let invitingPerson = "Inviting…"
    /// The remaining people wait behind the active invitation.
    package static let invitationQueued = "Queued"
    /// Already a member.
    package static let alreadyMember = "Already a member"
    /// The guest's hint for a person on another server.
    package static let guestInviteHint = "Invitations from a guest account may not reach people on other servers. A full account can invite them reliably."

    /// The row ending the suggestions while the server's directory is read.
    package static func searchingServer(_ server: String) -> String {
        server.isEmpty ? "Searching…" : "Searching \(server)…"
    }

    /// A result that had no answer in time.
    package static let noAnswer = "No answer yet"
    /// An invitation the server has not answered in time: it is still on its way.
    package static let inviteStillOnItsWay = "No answer yet. The invitation may still arrive."

    /// Add People's title when the room is not named.
    package static let addPeople = "Add people"

    // MARK: Browse Public Rooms (3.16.1)

    /// The directory page's title.
    package static let browseTitle = "Browse Public Rooms"
    /// The address band's label.
    package static let haveAnAddress = "Have an address?"
    /// The address field's placeholder.
    package static let addressPlaceholder = "#room:example.org or a link"
    /// Open.
    package static let open = "Open"
    /// Load More.
    package static let loadMore = "Load More"
    /// Joined.
    package static let joined = "Joined"
    /// The empty search's title.
    package static let noResults = "No Results"
    /// The empty search's body.
    package static let noResultsBody = "Check the spelling or try a new search."
    /// Request sent.
    package static let requestSent = "Request sent"
    /// A row whose join is queued behind the server's limit and not answered yet (C-153), as Join All's report says it.
    package static let joinQueued = "Will be joined shortly"
    /// A guest's caption on a row that would ask to join (3.16.2).
    package static let guestsCantAsk = "Guest accounts can't ask to join"
    /// A guest's row in a room whose `guest_can_join` is false (3.16.2).
    package static let guestsNotAllowed = "This conversation doesn't allow guests"
    /// A row of a room the account is banned from (3.16.2).
    package static let banned = "You're banned from this conversation"
    /// A pending request's button (3.16.2).
    package static let cancelRequest = "Cancel Request"
    /// A row whose earlier request to join was refused (3.16.2, [C60]).
    package static let requestNotAccepted = "Your request to join wasn't accepted"
    /// A refused request's button, which asks again (3.16.2, [C60]).
    package static let askAgain = "Ask Again"
    /// A guest caption's button (3.16.2).
    package static let createAccount = "Create Account…"
    /// The needs-an-invitation caption.
    package static let needsInvitation = "You need an invitation to join this conversation"
    /// A restricted child whose allowed rooms the account is in none of ([C60]).
    package static func membersOnly(_ name: String?) -> String {
        "Only members of \(name ?? "another space") can join this conversation"
    }

    /// The server the directory lists, "on example.org", in its header.
    package static func onServer(_ server: String) -> String {
        "on \(server)"
    }

    /// The search field's placeholder naming the chosen server.
    package static func searchRooms(on server: String) -> String {
        server.isEmpty ? "Search rooms" : "Search rooms on \(server)"
    }

    /// The empty directory's title.
    package static func noPublicRooms(on server: String) -> String {
        "No Public Rooms on \(server)"
    }

    /// A member count with grouped digits, "1,204 members".
    package static func members(_ count: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        let digits = formatter.string(from: NSNumber(value: count)) ?? String(count)
        return count == 1 ? "1 member" : "\(digits) members"
    }

    /// The directory list's accessibility name.
    package static func publicRoomsOn(_ server: String) -> String {
        "Public rooms on \(server)"
    }

    // MARK: Space browser (3.16.3)

    /// Join All.
    package static let joinAll = "Join All"
    /// New Group or Room's step 3 once the server has not answered the creation in time: it is still on its way.
    package static let creationStillOnItsWay =
        "Your server hasn't answered yet. Fabric keeps creating the room, and it appears in your list once it's made."
    /// Join All's question: who sees the joins.
    package static let joinAllSeen = "People in these rooms will see you join."
    /// Join All's card while the space's remaining pages load: nothing is joined meanwhile.
    package static let findingJoinsNothing = "Nothing is joined until you say so."
    /// The accessibility name of Join All's list of rooms.
    package static let joinAllListLabel = "Rooms to join"

    /// Join All's question: "Join 23 rooms in Engineering?".
    package static func joinAllQuestion(count: Int, space: String) -> String {
        let rooms = count == 1 ? "1 room" : "\(count) rooms"
        return space.isEmpty ? "Join \(rooms)?" : "Join \(rooms) in \(space)?"
    }

    /// The footer's live count after the person confirms Join All.
    package static func joiningRooms(remaining: Int) -> String {
        remaining == 1 ? "Joining 1 more room…" : "Joining \(remaining) more rooms…"
    }

    /// Join All's card while the space's remaining pages load.
    package static func findingEveryRoom(_ space: String) -> String {
        space.isEmpty ? "Finding every room in this space…" : "Finding every room in \(space)…"
    }

    /// The rooms Join All leaves because they take a request, named apart.
    package static func joinAllLeavesAsking(_ names: [String]) -> String {
        "Not joined, as \(names.count == 1 ? "it takes" : "they take") a request to join: \(names.joined(separator: ", "))."
    }
    /// The space browser's title while the space's name is not known.
    package static let conversationsTitle = "Conversations"
    /// The empty space's title.
    package static let noConversations = "No Conversations"
    /// The empty space's body while the space's name is not known.
    package static let conversationsAddedHere = "Conversations added to this space appear here."

    /// The space browser's title.
    package static func conversationsIn(_ space: String) -> String {
        "Conversations in \(space)"
    }

    /// The empty space's body.
    package static func conversationsAddedTo(_ space: String) -> String {
        "Conversations added to \(space) appear here."
    }

    // MARK: Preview and join sheets (3.15)

    /// The encrypted intro line.
    package static let encryptedLine = "Messages here are end-to-end encrypted."
    /// The Ask to join sheet's sentence.
    package static let askSentence = "The people who manage it decide whether to let you in."
    /// The request field's placeholder.
    package static let requestPlaceholder = "Add a message (optional)"
    /// Ask to Join's popover button, which sends the request.
    package static let sendRequest = "Send Request"

    /// The Join sheet's title.
    package static func joinTitle(_ room: String?) -> String {
        room.map { "Join \u{201C}\($0)\u{201D}?" } ?? "Join this conversation?"
    }

    /// The Ask to join sheet's title.
    package static func askTitle(_ room: String?) -> String {
        room.map { "Ask to join \u{201C}\($0)\u{201D}?" } ?? "Ask to join this conversation?"
    }

    // MARK: Room settings (3.18)

    /// The group labels of the Settings tab, in order.
    package static let settingsGroups = ["General", "Access", "History", "Encryption", "Permissions", "Moderation", "Stickers and emoji", "Advanced"]
    /// The read-only line.
    package static let onlyAdmins = "Only admins can change this."
    /// The topic's empty value.
    package static let addATopic = "Add a topic"
    /// Allow guests.
    package static let allowGuests = "Allow guests"
    /// The Allow Guests line.
    package static let allowGuestsLine = "People using guest accounts can join this conversation."
    /// New members can read.
    package static let newMembersCanRead = "New members can read"
    /// Encryption.
    package static let encryption = "Encryption"
    /// Encryption can't be turned off.
    package static let encryptionFixed = "Encryption can't be turned off."
    /// Not encrypted.
    package static let notEncrypted = "Not encrypted"
    /// Turn on encryption….
    package static let turnOnEncryption = "Turn on encryption…"
    /// Internal ID.
    package static let internalID = "Internal ID"
    /// Copy.
    package static let copy = "Copy"
    /// Name and Photo.
    package static let nameAndPhoto = "Name and photo"
    /// A chosen file that is not a picture (3.18.2).
    package static func notAPicture(_ file: String) -> String {
        "\u{201C}\(file)\u{201D} isn't a picture Fabric can use. Choose a PNG, JPEG, HEIC or GIF."
    }
    /// The photo's Edit menu item that opens the image panel.
    package static let choosePhoto = "Choose Photo\u{2026}"
}

/// A join rule as the room forms offer it (3.17.2's table), in the list's order.
nonisolated package enum FormJoinRule: Sendable, Hashable, CaseIterable {
    /// `invite`.
    case invite
    /// `restricted`.
    case restricted
    /// `knock`.
    case knock
    /// `knock_restricted`.
    case knockRestricted
    /// `public`.
    case `public`

    /// Whether the rule asks (a request to join is answered by people who can invite).
    package var asks: Bool {
        self == .knock || self == .knockRestricted
    }

    /// Whether the rule names a space.
    package var namesSpace: Bool {
        self == .restricted || self == .knockRestricted
    }
}
