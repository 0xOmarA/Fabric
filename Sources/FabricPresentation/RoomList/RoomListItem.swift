package import FabricCore
package import FabricProtocol
package import FabricStore
package import FabricSync
internal import Foundation

/// One row of the room list as the cell shows it (ES 1.8.4): built off the main actor from DC's list row and the
/// room's summary, so the cell only assigns values.
///
/// A degraded room keeps its last good summary with a repair marker and never leaves the list (C88); failed and
/// pending sends show in every filter (DC 10.6, R12).
nonisolated package struct RoomListItem: Sendable, Identifiable, Equatable {
    package let id: RoomId
    package let section: ListSection
    package let title: RoomTitle
    /// The same order key used to page this row in the store.
    package let sidebarOrder: [UInt8]
    /// Fetched beyond the page solely to show unread rooms in collapsed sections or under the Unread filter.
    package let unreadBeyondPage: Bool
    /// The tag sections whose current pages include this room, by display name and stored tag order.
    package let pagedTags: [String: [UInt8]]?
    /// This row is outside the ordinary sections' pages.
    package let tagPageOnly: Bool
    package let avatar: RoomAvatar
    /// What the second line shows.
    package let preview: RoomPreview
    /// The message behind the preview, independent of its formatting and date.
    package let latest: LatestItemRecord
    package private(set) var badge: RoomBadge
    /// Whether it is a direct chat.
    package let directness: Directness
    /// Its encryption as the list shows it.
    package let encryption: EncryptionDisplay
    /// Its outgoing state.
    package let sendQueue: SendQueueState
    /// Whether it is degraded (shown with a repair marker).
    package let health: SummaryHealth
    /// Whether it is a room or a space (the Home list shows a space only as an invitation, DESIGN.md 3.5.2).
    package let kind: RoomKind
    /// Who may join it, which picks the compact row's glyph (3.4.4: never encryption).
    package let access: RoomAccessGlyph
    /// Whether its alerts are hidden (a mute or mentions-only room rule, W7.2's read).
    package let alerts: RowAlerts
    /// A group direct conversation's two stacked members (C28 rule 2), each with their photo; empty for any other room.
    package let stack: [StackMember]
    /// Whether the room carries the Favourites tag, regardless of its row's section.
    package let favourite: Bool
    /// Whether the room carries the Low Priority tag.
    package let lowPriority: Bool
    /// The user tags it carries (`tags.md` `u.*` and bare tags), each with its `order`, for the tag sections.
    package let userTags: [RowUserTag]
    /// Its latest activity's server time in milliseconds, 0 when never bumped (the Home row's time).
    package let activity: Int64
    /// The preview date in the DMs view, or nil in the other scopes.
    package let directMessageDate: DirectMessageDate?
    /// Whether the account belongs to it or the list holds it after a removal or a ban.
    package let standing: RoomListStanding
    /// For a room with no name whose title lists its other members, how many others it has (the names listed and the
    /// count after them), and for a named direct conversation with two or more others, how many it holds; nil for any
    /// other room. A direct conversation with two or more shows the group glyph (C34).
    package let otherMembers: Int?
    /// The person of a one-to-one direct conversation (its one other joined or invited member), whose default avatar
    /// the row shows so it matches theirs everywhere else (C28); nil for any other room.
    package let directPeer: UserId?
    /// The first of a group direct conversation's other members by user ID, whose avatar its row's group glyph shows
    /// with the count, as Slack's group DMs do; nil for any other room.
    package let groupLead: UserId?
    /// The photo of a direct conversation's person (the peer, or the group's first member) from their member event,
    /// which the row shows in place of their default avatar, as their messages do; nil without one.
    package let personAvatar: MxcUri?
    /// Who the row is drawn as (`ConversationFaces`): a person's conversation is that person, by their user ID, whether
    /// or not the account's data marks it direct and also after they left; a room is its monogram.
    package let face: ConversationFace
    /// The server of the conversation's person, dimmed after the name, when they are from another server than the
    /// account's and named like someone the account shares a conversation with (`PersonAsides.lookAlike`); nil otherwise.
    package let peerAside: ServerName?
    /// Published addresses can be found even when a room has a separate display name.
    package let addresses: [RoomAlias]
    /// Shown only when two different people or rooms have the same name.
    package private(set) var addressLabel: AddressLabel?
    /// A distinct inviter is more useful than an opaque room ID for two
    /// invitations with the same title. The actual room address never changes.
    package private(set) var compactInviter: String?
    /// The words after a long opening shared by several different room names.
    package private(set) var titleTail: String?

    nonisolated package struct AddressLabel: Hashable, Sendable {
        package let full: String
        package let text: String
        package let compact: String

        package init(full: String, text: String? = nil, compact: String? = nil) {
            self.full = full
            self.text = text ?? full
            self.compact = compact ?? self.text
        }
    }

    /// A handle that matched in Find explains a result whose visible name did not match.
    package func showingAddress(of peer: UserId) -> Self {
        var result = self
        if addressLabel == nil { result.addressLabel = AddressLabel(full: peer.rawValue) }
        return result
    }

    /// Whether it is the account's own conversation, which Slack names "(you)" after the account's name.
    package let ownConversation: Bool

    /// An item from its parts; the facts revision 3's rows add default to an ordinary joined room.
    package init(
        id: RoomId, section: ListSection, title: RoomTitle, avatar: RoomAvatar, preview: RoomPreview, badge: RoomBadge, directness: Directness,
        encryption: EncryptionDisplay, sendQueue: SendQueueState, health: SummaryHealth, kind: RoomKind = .room, access: RoomAccessGlyph = .closed,
        alerts: RowAlerts = .shown, userTags: [RowUserTag] = [], activity: Int64 = 0, directMessageDate: DirectMessageDate? = nil,
        standing: RoomListStanding = .member, otherMembers: Int? = nil,
        directPeer: UserId? = nil, groupLead: UserId? = nil, personAvatar: MxcUri? = nil, face: ConversationFace? = nil,
        favourite: Bool? = nil, lowPriority: Bool? = nil, stack: [StackMember] = [], peerAside: ServerName? = nil,
        ownConversation: Bool = false, sidebarOrder: [UInt8] = [], unreadBeyondPage: Bool = false,
        pagedTags: [String: [UInt8]]? = nil, tagPageOnly: Bool = false, addresses: [RoomAlias] = [], latest: LatestItemRecord = .none
    ) {
        self.id = id
        self.addresses = addresses
        self.ownConversation = ownConversation
        self.peerAside = peerAside
        self.section = section
        self.title = title
        self.sidebarOrder = sidebarOrder
        self.unreadBeyondPage = unreadBeyondPage
        self.pagedTags = pagedTags
        self.tagPageOnly = tagPageOnly
        self.avatar = avatar
        self.preview = preview
        self.latest = latest
        self.badge = badge
        self.directness = directness
        self.encryption = encryption
        self.sendQueue = sendQueue
        self.health = health
        self.kind = kind
        self.access = access
        self.alerts = alerts
        self.stack = stack
        self.favourite = favourite ?? (section == .favourites)
        self.lowPriority = lowPriority ?? (section == .lowPriority)
        self.userTags = userTags
        self.activity = activity
        self.directMessageDate = directMessageDate
        self.standing = standing
        self.otherMembers = otherMembers
        self.directPeer = directPeer
        self.groupLead = groupLead
        self.personAvatar = personAvatar
        // Built without a face (tests, older callers): the facts it was given decide, as the list's rule does.
        self.face =
            face ?? directPeer.map(ConversationFace.person) ?? groupLead.map { .group(lead: $0, others: otherMembers ?? 2) }
            ?? (directness == .direct ? .personNotKnown : .room)
    }

    /// Resolve collisions before the sidebar splits the page into sections or
    /// filters it for a search. Several rooms with one person are not a collision.
    static func distinguishNames(in items: inout [RoomListItem], own: UserId) {
        let people = DisplayNames.ambiguousIDs(items.compactMap { item -> (UserId, String)? in
            guard let peer = item.directPeer, case .plain(let title) = item.title else { return nil }
            return (peer, title.revealForDisplay())
        })
        let namedRooms = items.indices.compactMap { index -> (index: Int, text: String)? in
            guard case .room = items[index].face, case .plain(let title) = items[index].title else { return nil }
            return (index, title.revealForDisplay())
        }
        let rooms = DisplayNames.ambiguousIDs(namedRooms.map { (items[$0.index].id, $0.text) })
        // Omit only the prefix shared by the entire series. Pairwise abbreviation can
        // turn both “Seasonal calendar 007” and “Seasonal campaigns 007” into “Seasonal… 007”.
        let long = namedRooms.filter { $0.text.utf8.count > 12 && !rooms.contains(items[$0.index].id) }
        // If the grouping prefix stops partway through the next word,
        // “Autumn circulation” would hide the distinguishing labels of every
        // “Autumn collection” room. Finish that word before grouping.
        let families = Dictionary(grouping: long) { entry in
            let prefix = entry.text.prefix(8)
            guard prefix.last?.isLetter == true, prefix.contains(where: \.isWhitespace) else { return prefix }
            let rest = entry.text[prefix.endIndex...].prefix(while: \.isLetter)
            return entry.text[..<rest.endIndex]
        }
        for group in families.values where group.count > 1 {
            let prefix = group.dropFirst().reduce(group[0].text) { $0.commonPrefix(with: $1.text) }
            let word = prefix.reversed().prefix(6).prefix { $0.isLetter || $0.isNumber }
            let start = prefix.count - word.count
            guard start >= 8 else { continue }
            // A single word can carry the distinction between “Arabic edition” and
            // “French edition”. Keep the rest when that word is itself shared.
            let tails = group.map { (index: $0.index, text: $0.text.dropFirst(start)) }
            for (word, matches) in Dictionary(grouping: tails, by: { $0.text.prefix { !$0.isWhitespace } }) {
                for match in matches where !match.text.isEmpty {
                    items[match.index].titleTail = String(matches.count == 1 && !word.isEmpty ? word : match.text)
                }
            }
        }
        guard !people.isEmpty || !rooms.isEmpty else { return }
        let aliases = distinguishingAddresses(items.compactMap { item -> (RoomId, String?)? in
            guard rooms.contains(item.id) else { return nil }
            return (item.id, item.addresses.first?.rawValue)
        })
        var addresses: [RoomId: String] = [:]
        var invitations: [(RoomId, String?)] = []
        for item in items {
            let address: String
            if let peer = item.directPeer, peer != own, people.contains(peer) {
                address = peer.rawValue
            } else if let alias = aliases[item.id] {
                address = alias
            } else {
                continue
            }
            guard item.title != .plain(UserText(address)) else { continue }
            addresses[item.id] = address
            if address.first == "!", case .invitation(let sender) = item.preview {
                invitations.append((item.id, sender.user.rawValue))
            }
        }
        let labels = addressLabels(addresses, own: own)
        let inviters = addressLabels(distinguishingAddresses(invitations), own: own)
        for index in items.indices {
            let id = items[index].id
            items[index].addressLabel = labels[id]
            if let inviter = inviters[id], inviter.full.first == "@" {
                items[index].compactInviter = inviter.compact
            }
        }
    }

    /// A lone result can have a namesake in Home. A page can also have matching
    /// destinations when neither is in the sidebar. Count rooms, not messages.
    package static func addressLabels(
        for rooms: [RoomId: (name: String, address: String?)], in sidebar: [RoomListItem], own: UserId? = nil
    ) -> [RoomId: AddressLabel] {
        guard !rooms.isEmpty else { return [:] }
        let matches = DisplayNames.ambiguousIDs(rooms.map { ($0.key, $0.value.name) })
        var known: [RoomId: String] = [:]
        for row in sidebar where rooms[row.id] != nil {
            if let address = row.addressLabel { known[row.id] = address.full }
            else if matches.contains(row.id) { known[row.id] = row.addresses.first?.rawValue }
        }
        let choices = rooms.compactMap { room, destination -> (RoomId, String?)? in
            guard matches.contains(room) || known[room] != nil else { return nil }
            return (room, destination.address ?? known[room])
        }
        return addressLabels(distinguishingAddresses(choices), own: own)
    }

    /// Full addresses identify the destination to assistive tools. The shorter
    /// forms must still differ in a narrow sidebar, draft or forwarding picker.
    /// Only omit a local server when the caller knows the account.
    package static func addressLabels<ID: Hashable>(_ addresses: [ID: String], own: UserId? = nil) -> [ID: AddressLabel] {
        let suffix = own.map { ":" + $0.server.rawValue }
        let names = addresses.map { room, address in
            // Two conversations with one person can add a second address after the handle.
            let local: String
            if let suffix, address.hasSuffix(suffix), address.hasPrefix("@") || address.hasPrefix("#") || address.hasPrefix("!") {
                local = String(address.dropLast(suffix.count))
            } else {
                local = address
            }
            return (room: room, full: address, text: DisplayNames.visible(local))
        }.sorted { $0.text < $1.text }
        var labels: [ID: AddressLabel] = [:]
        for (index, (room, full, text)) in names.enumerated() {
            // Preserve the first difference, even if both ends truncate the same way.
            let before = index > 0 ? text.commonPrefix(with: names[index - 1].text) : ""
            let after = index + 1 < names.count ? text.commonPrefix(with: names[index + 1].text) : ""
            let prefix = before.count > after.count ? before : after
            let compact: String
            if text.first == "!", text.count > 7 {
                // An opaque room ID is a last resort. It must not displace the room name.
                let start = prefix.count < 6 ? 1 : prefix.count - 2
                let rest = text.dropFirst(start)
                compact = (start == 1 ? "!" : "!…") + rest.prefix(5) + (rest.count > 5 ? "…" : "")
            } else if text.count > 12, prefix.count >= 8, prefix.count < text.count {
                let partial = prefix.reversed().prefix(3).prefix { !".-_/".contains($0) }
                compact = String(text.prefix(1)) + "…" + text.dropFirst(prefix.count - partial.count)
            } else {
                compact = text
            }
            labels[room] = AddressLabel(full: full, text: text.first == "!" ? compact : text, compact: compact)
        }
        return labels
    }

    /// An alias is a label, never a navigation target. When two rooms claim the
    /// same address, use the actual room IDs so the choices still differ.
    package static func distinguishingAddresses(_ rooms: [(RoomId, String?)]) -> [RoomId: String] {
        let repeated = DisplayNames.ambiguousIDs(rooms.compactMap { room, alias in alias.map { (room, $0) } })
        var addresses: [RoomId: String] = [:]
        for (id, alias) in rooms { addresses[id] = repeated.contains(id) ? id.rawValue : alias ?? id.rawValue }
        return addresses
    }

    /// A presentation of this row with its unread badge cleared while the read is being committed.
    func presentingRead() -> Self {
        var item = self
        item.badge = .none
        return item
    }
}

/// A DMs row's date in server milliseconds. The two fields match the DMs page query's order.
nonisolated package struct DirectMessageDate: Sendable, Equatable {
    /// The timestamp of the summary's preview event.
    package let preview: Int64?
    /// Creation or own membership time when there is no preview event.
    package let room: Int64?

    /// The preview time, falling back to the room's time when the preview has no dated event.
    package var timestamp: Int64? { preview ?? room }

    /// A date read alongside the summary pointer and room state.
    package init(preview: Int64?, room: Int64? = nil) {
        self.preview = preview
        self.room = room
    }
}

/// Who may join a room, as the compact row's glyph shows it (DESIGN.md 3.4.4, C34, `m.room.join_rules`).
nonisolated package enum RoomAccessGlyph: Sendable, Hashable {
    /// A public room, or an invite whose stripped state omits the rule.
    case open
    /// Joining requires an invitation, approval or another membership.
    case closed

    /// The glyph of what the room's join rule is known to be.
    package init(joinRule: JoinRuleReading) {
        switch joinRule {
        case .rule("public"), .notKnown: self = .open
        case .rule, .absent: self = .closed
        }
    }
}

/// Whether a room's alerts are hidden (DESIGN.md 3.4.4's marks table).
nonisolated package enum RowAlerts: Sendable, Hashable {
    /// The account's alerts apply.
    case shown
    /// Hide Alerts is on: the row is muted and never turns Bold.
    case hidden
}

/// One user tag a room carries.
nonisolated package struct RowUserTag: Sendable, Hashable {
    /// The tag's name in `m.tag`.
    package let name: TagName
    /// The name shown (the part after `u.`, or a bare tag as it is).
    package let displayName: String
    /// The tag's `order` as a number, when given.
    package let order: Double?

    package init(name: TagName, displayName: String, order: Double?) {
        self.name = name
        self.displayName = displayName
        self.order = order
    }
}

nonisolated package enum RoomAvatar: Sendable, Hashable {
    /// The room's (or its only hero's) image, fetched through `MediaRepository` at the list's thumbnail size.
    case media(MxcUri)
    /// No image; the cell draws the title's initial.
    case none
}

/// What a room row's second line shows (DC 10.3).
/// One member of a group conversation's two-person stack: who, and the photo their member event names.
nonisolated package struct StackMember: Sendable, Hashable {
    package let user: UserId
    /// Their photo, nil without one.
    package let photo: MxcUri?

    /// A stacked member.
    package init(user: UserId, photo: MxcUri?) {
        self.user = user
        self.photo = photo
    }
}

/// What a room's row says under its name: the latest message's text or another kind of preview.
nonisolated package enum RoomPreview: Sendable, Hashable {
    /// Consecutive messages from the same person in a one-to-one conversation, oldest first.
    case exchange(earlier: [UserText], latest: UserText)
    /// The latest message's plain projection, truncated by the summary projection.
    case text(UserText)
    /// The latest message cannot be decrypted yet.
    case undecryptable
    /// The latest message is from a device its owner has not cross-signed: "Alice sent a message from an unverified
    /// device", with the sender's name and never its content (owner decision 16, answer 5; CR-W7-22).
    case fromUnverifiedDevice(UserText)
    /// The latest message arrived in clear in a room this Mac knows to be encrypted: "Not encrypted: " before its text
    /// or "Attachment" (`RoomPreview.notEncrypted`).
    case notEncrypted(ClearPreview)
    /// The account's own latest message, its text or an attachment, said after "You:" as Slack's DMs list does.
    case yours(ClearPreview)
    /// In a group DM, identify the other person who sent the most recent message.
    case groupMessage(sender: UserText, ClearPreview)
    /// The latest message was redacted.
    case redacted
    /// The attachment's sanitised filename on the direct messages page.
    case file(SafeFileName)
    /// The latest message is media without text.
    case media
    /// The user's own message that is still on its way or failed.
    case outgoing(TransactionId)
    /// The user's own message waiting only because the account is suspended: "Waiting · Account suspended", the
    /// transcript's words, never "Sending" and never a failure mark (DESIGN §3.12.2, C-244).
    case waitingSuspended(TransactionId)
    /// The user's own message waiting its turn behind a message of the conversation that was not sent: "Waiting · A
    /// message above wasn't sent", as its transcript row says it waits; the row keeps its not-delivered mark, since the
    /// message above needs the person (C-244).
    case waitingBehindNotSent(TransactionId)
    /// A pending invitation: "Sam Taylor (@sam:example.org) invited you", with the inviter's name and always their user
    /// ID, since the name is theirs to choose (DESIGN.md C34; hostile-input A6).
    case invitation(from: InviterName)
    /// A room the account asked to join ("Request sent", DESIGN.md C34).
    case requestSent
    /// The latest event is a membership change or a call, which DC's summary leaves to presentation to describe by its
    /// type (DC 10.3): "You joined", "Ben Ortiz was invited", "Ava Chen started a video call", as its transcript row
    /// says it, so a conversation with no message yet still has its preview line, as every row of Slack's DMs list has.
    case event(LatestEventLine)
    /// Nothing to preview.
    case none
}

/// What a latest message that arrived in clear in an encrypted room previews after "Not encrypted".
nonisolated package enum ClearPreview: Sendable, Hashable {
    /// Its plain projection.
    case text(UserText)
    case file(SafeFileName)
    /// It is media without text.
    case media
}

/// What a room's latest event says when it is a membership change or a call (`RoomPreview.event`).
nonisolated package enum LatestEventLine: Sendable, Hashable {
    /// A member joined.
    case joined(PreviewPerson)
    /// A member left.
    case left(PreviewPerson)
    /// Someone else was invited.
    case invited(PreviewPerson)
    /// A call was placed, with video or not.
    case callStarted(PreviewPerson, video: Bool)
    /// An in-room verification request, said as its conversation line says it: who asked whom and how it came out
    /// (3.14.7), never the request's fallback body.
    case verification(VerificationRequestLine)
}

/// Who a latest event line names: the account's own user ("You"), or a member by their name in the room (their user
/// ID while the room names nobody).
nonisolated package enum PreviewPerson: Sendable, Hashable {
    /// The account's own user.
    case you
    /// Another member.
    case named(UserText)
}

/// A room row's badge (ES 1.8.4: counts from DC; `atLeast` shows "n+").
nonisolated package enum RoomBadge: Sendable, Hashable {
    /// Nothing unread.
    case none
    /// Mentions and keywords: the most prominent badge.
    case highlight(BadgeCount)
    case notify(BadgeCount)
    /// Unread messages that do not notify: a quiet dot.
    case quiet
    case markedUnread
    /// The counts projection has not counted the room yet; nothing is claimed.
    case notCounted

    /// The badge of a list row's counts.
    package init(_ unread: RoomListUnread) {
        guard case .counted(let totals) = unread else {
            self = .notCounted
            return
        }
        let exact = totals.uncertainty.rawValue == 0
        let count = { (value: Int64) -> BadgeCount in
            let clamped = Int(clamping: value)
            return exact ? .exact(clamped) : .atLeast(clamped)
        }
        if totals.highlight > 0 {
            self = .highlight(count(totals.highlight))
        } else if totals.notify > 0 {
            self = .notify(count(totals.notify))
        } else if totals.unread > 0 {
            self = .quiet
        } else if totals.marked == .yes {
            self = .markedUnread
        } else {
            self = .none
        }
    }
}

/// Who sent a pending invitation, as a row or the invitation's bar names them: the display name the invitation gives
/// them, which they chose and which proves nothing, and their user ID, which every such surface shows beside it.
nonisolated package struct InviterName: Sendable, Hashable {
    package let user: UserId
    /// The display name the invitation gives them; nil when it gives none, or only their ID.
    package let name: UserText?

    /// A name from its parts; a name that is the user ID itself is no name.
    package init(user: UserId, name: UserText?) {
        self.user = user
        self.name = name.flatMap { $0.revealForDisplay() == user.rawValue ? nil : $0 }
    }

    package init(_ person: InvitingPerson) {
        self.init(user: person.user, name: person.name.map(UserText.init))
    }
}
