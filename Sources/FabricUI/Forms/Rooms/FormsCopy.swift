internal import Foundation

/// The words of revision 3's room forms (DESIGN.md 3.15 to 3.18): New Message, New Group or Room, Add People, Browse
/// Public Rooms, the space browser, the room preview, the join sheets and the Settings tab. Captions carry no closing
/// period, as [C60]'s do.
///
/// ```swift
/// FormsCopy.step(2, of: 3)    // "Step 2 of 3"
/// ```
nonisolated package enum FormsCopy {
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
    /// Done.
    package static let done = "Done"
    /// Add.
    package static let add = "Add"
    /// Save Changes.
    package static let saveChanges = "Save Changes"
    /// Try Again.
    package static let tryAgain = "Try Again"
    /// Edit.
    package static let edit = "Edit"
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
    /// The topic field's label.
    package static let topicLabel = "Topic"
    /// The topic field's placeholder.
    package static let topicPlaceholder = "What it's about (optional)"
    /// The join-rule list's label.
    package static let whoCanJoin = "Who can join"
    /// The encryption row's title.
    package static let encryptionTitle = "End-to-end encryption"
    /// The encryption row's line.
    package static let encryptionLine = "Can't be turned off later."
    /// The people field's label.
    package static let peopleLabel = "People"
    /// The people field's placeholder.
    package static let peoplePlaceholder = "Name, Matrix ID or email address"
    /// The people field's placeholder for a guest.
    package static let guestPeoplePlaceholder = "Name or Matrix ID"
    /// The line under a list holding an asking rule.
    package static let requestsLine = "Requests to join appear in the member list. People who can invite choose who joins."
    /// The co-creator line.
    package static let coCreatorLine = "Co-creators have full control of the conversation, like you, and can't be demoted."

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

    /// A ticked co-creator's chip, read by VoiceOver.
    package static func coCreatorAccessibility(_ name: String) -> String {
        "\(name), co-creator"
    }

    /// The label of a join rule (3.17.2's table), naming `space` for the space-naming rules.
    package static func joinRuleLabel(_ rule: FormJoinRule, space: String?) -> String {
        switch rule {
        case .invite: "Only Invited People"
        case .restricted: space.map { "People in \($0)" } ?? "People in a Space"
        case .knock: "People Who Ask to Join"
        case .knockRestricted: space.map { "People in \($0) or Who Ask to Join" } ?? "People in a Space or Who Ask to Join"
        case .public: "Anyone"
        }
    }

    /// The line under a join rule (3.17.2's table).
    package static func joinRuleLine(_ rule: FormJoinRule, space: String?) -> String {
        switch rule {
        case .invite: "People join when someone invites them."
        case .restricted: space.map { "Members of \($0) can join without an invitation." } ?? "Members of the space can join without an invitation."
        case .knock: "Anyone can ask to join."
        case .knockRestricted: space.map { "Members of \($0) can join. Anyone else can ask." } ?? "Members of the space can join. Anyone else can ask."
        case .public: "Anyone who finds it can join."
        }
    }

    // MARK: Add People (3.17.3)

    /// The Add People title before the room's glyph and name.
    package static let addPeopleTo = "Add People to"
    /// Invited.
    package static let invited = "Invited"
    /// Already a member.
    package static let alreadyMember = "Already a member"
    /// The guest's hint for a person on another server.
    package static let guestInviteHint = "Invitations from a guest account may not reach people on other servers. A full account can invite them reliably."
    /// The line when invite power is lost.
    package static let invitePowerLost = "You can no longer invite people to this conversation."

    /// The row ending the suggestions while the server's directory is read.
    package static func searchingServer(_ server: String) -> String {
        server.isEmpty ? "Searching…" : "Searching \(server)…"
    }

    /// A result that had no answer in time.
    package static let noAnswer = "No answer yet"

    // MARK: New Message (3.17.1)

    /// The New Message pane's title.
    package static let newMessageTitle = "New Message"
    /// The To row's label.
    package static let to = "To:"
    /// The people picker's label.
    package static let addPeople = "Add People"

    /// The composer's placeholder for the chosen people.
    package static func messagePlaceholder(_ names: [String]) -> String? {
        switch names.count {
        case 0: nil
        case 1: "Message \(names[0])"
        case 2: "Message \(names[0]) and \(names[1])"
        default: "Message \(names.dropLast().joined(separator: ", ")) and \(names[names.count - 1])"
        }
    }

    /// The New Message row's title in the list for the chosen people.
    package static func newMessageRow(_ names: [String]) -> String {
        switch names.count {
        case 0: "New Message"
        case 1: "New Message to \(names[0])"
        default: "New Message to \(names[0]) and \(names.count - 1) \(names.count == 2 ? "other" : "others")"
        }
    }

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
    /// The offline line.
    package static let directoryOffline = "Browsing public rooms needs a connection."
    /// Request sent.
    package static let requestSent = "Request sent"
    /// Cancel Request.
    package static let cancelRequest = "Cancel Request"
    /// The refused request's caption.
    package static let requestRefused = "Your request to join wasn't accepted"
    /// Ask Again.
    package static let askAgain = "Ask Again"
    /// The needs-an-invitation caption.
    package static let needsInvitation = "You need an invitation to join this conversation"
    /// The banned caption.
    package static let banned = "You're banned from this conversation"
    /// The guest-access caption.
    package static let noGuests = "This conversation doesn't allow guests"
    /// The guest's knock caption.
    package static let guestsCantAsk = "Guest accounts can't ask to join"
    /// Create Account….
    package static let createAccount = "Create Account…"
    /// Will join shortly.
    package static let willJoinShortly = "Will join shortly"

    /// The server chip, "on example.org".
    package static func onServer(_ server: String) -> String {
        "on \(server)"
    }

    /// The search field's placeholder naming the chosen server.
    package static func searchRooms(on server: String) -> String {
        "Search rooms on \(server)"
    }

    /// The empty directory's title.
    package static func noPublicRooms(on server: String) -> String {
        "No Public Rooms on \(server)"
    }

    /// The unreachable server's line.
    package static func notResponding(_ server: String) -> String {
        "\(server) isn't responding."
    }

    /// The guest's refused directory.
    package static func hiddenFromGuests(_ server: String) -> String {
        "\(server) doesn't show its room directory to guests."
    }

    /// The restricted caption.
    package static func onlyMembers(of space: String) -> String {
        "Only members of \(space) can join this conversation"
    }

    /// The room-version caption.
    package static func cantJoin(server: String) -> String {
        "\(server) can't join this conversation"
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
    /// The space browser's title while the space's name is not known.
    package static let conversationsTitle = "Conversations"
    /// Add Conversations….
    package static let addConversations = "Add Conversations…"
    /// The empty space's title.
    package static let noConversations = "No Conversations"

    /// The space browser's title.
    package static func conversationsIn(_ space: String) -> String {
        "Conversations in \(space)"
    }

    /// The empty space's body.
    package static func conversationsAddedTo(_ space: String) -> String {
        "Conversations added to \(space) appear here."
    }

    // MARK: Preview and join sheets (3.15)

    /// The peekless intro's line where the bar offers Join.
    package static let joinToSee = "Join to see messages"
    /// The peekless intro's line where the bar offers Ask to Join.
    package static let askToSee = "Ask to join to see messages"
    /// The encrypted intro line.
    package static let encryptedLine = "Messages here are end-to-end encrypted."
    /// The unencrypted intro line.
    package static let notEncryptedLine = "Messages here are not encrypted."
    /// The Ask to join sheet's sentence.
    package static let askSentence = "The people who manage it decide whether to let you in."
    /// The request field's placeholder.
    package static let requestPlaceholder = "Add a message (optional)"
    /// Decline.
    package static let decline = "Decline"

    /// The Join sheet's title.
    package static func joinTitle(_ room: String?) -> String {
        room.map { "Join \u{201C}\($0)\u{201D}?" } ?? "Join this conversation?"
    }

    /// The Ask to join sheet's title.
    package static func askTitle(_ room: String?) -> String {
        room.map { "Ask to join \u{201C}\($0)\u{201D}?" } ?? "Ask to join this conversation?"
    }

    /// The invitation line of the intro.
    package static func invitedYou(_ name: String) -> String {
        "\(name) invited you"
    }

    /// Block someone….
    package static func block(_ name: String) -> String {
        "Block \(name)…"
    }

    /// The dimmed peek's accessibility name.
    package static func previewOf(_ room: String) -> String {
        "Preview of \(room)"
    }

    // MARK: Room settings (3.18)

    /// The group labels of the Settings tab, in order.
    package static let settingsGroups = ["General", "Access", "History", "Encryption", "Permissions", "Moderation", "Stickers and Emoji", "Advanced"]
    /// The read-only line.
    package static let onlyAdmins = "Only admins can change this."
    /// The topic's empty value.
    package static let addATopic = "Add a topic"
    /// Main address.
    package static let mainAddress = "Main address"
    /// The main address line.
    package static let mainAddressLine = "People can find and join this conversation with its addresses."
    /// Allow Guests.
    package static let allowGuests = "Allow Guests"
    /// The Allow Guests line.
    package static let allowGuestsLine = "People using guest accounts can join this conversation."
    /// The directory switch.
    package static let visibleInDirectory = "Visible in the Room Directory"
    /// New members can read.
    package static let newMembersCanRead = "New members can read"
    /// Encryption.
    package static let encryption = "Encryption"
    /// Encryption can't be turned off.
    package static let encryptionFixed = "Encryption can't be turned off."
    /// Not encrypted.
    package static let notEncrypted = "Not encrypted"
    /// Turn On Encryption….
    package static let turnOnEncryption = "Turn On Encryption…"
    /// Permissions.
    package static let permissions = "Permissions"
    /// Roles.
    package static let roles = "Roles"
    /// Banned People.
    package static let bannedPeople = "Banned People"
    /// No one is banned.
    package static let noOneBanned = "No one is banned."
    /// Blocked Servers.
    package static let blockedServers = "Blocked Servers"
    /// No servers are blocked.
    package static let noServersBlocked = "No servers are blocked."
    /// Policy server.
    package static let policyServer = "Policy server"
    /// None.
    package static let none = "None"
    /// Room version.
    package static let roomVersion = "Room version"
    /// Internal ID.
    package static let internalID = "Internal ID"
    /// Copy.
    package static let copy = "Copy"
    /// Upgrade Room….
    package static let upgradeRoom = "Upgrade Room…"
    /// Unban.
    package static let unban = "Unban"
    /// Name and Photo.
    package static let nameAndPhoto = "Name and Photo"
    /// The pack encryption line.
    package static let packsNotEncrypted = "Pack images aren't encrypted, so your server can see them."
    /// No packs.
    package static let noPacks = "No sticker or emoji packs yet."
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
