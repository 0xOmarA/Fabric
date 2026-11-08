package import AppKit
package import FabricAccount
package import FabricCore
internal import FabricAPI
internal import FabricE2EE
internal import FabricJSON
internal import FabricPresentation
internal import FabricProtocol
internal import FabricStore
internal import FabricStrings
package import FabricSync
package import FabricUI

/// The details the window has open (DESIGN.md 3.13.1): the details sheet of a room, group or space with its window
/// and its member feed, or the profile panel of a one-to-one conversation in the right card slot.
@MainActor
package final class WindowDetails {
    /// The details sheet, while open.
    package internal(set) var sheet: DetailsSheetController?
    /// The sheet's window: attached to the main window on screen, kept for renders off screen.
    package internal(set) var sheetWindow: NSWindow?
    /// The Members tab's feed.
    package internal(set) var feed: DetailsMembersFeed?
    /// The profile panel, while open.
    package internal(set) var panel: ProfilePanelController?
    /// The conversation the open details belong to.
    package internal(set) var room: RoomId?

    /// Nothing open.
    init() {}

    /// What is open, for tests and diagnostics.
    package var form: DetailsForm {
        if sheet != nil {
            return .sheet
        }
        if panel != nil {
            return .panel
        }
        return .none
    }
}

/// The form the open details take (3.13.1).
nonisolated package enum DetailsForm: Sendable, Equatable {
    /// Nothing is open.
    case none
    /// The details sheet (a room, a group, a space).
    case sheet
    /// The profile panel (a one-to-one conversation).
    case panel
}

extension MainWindowController {
    /// ⌥⌘I: closes open details, or opens the shown conversation's in their form: the sheet for a room or a group, the
    /// profile panel for a one-to-one conversation; nothing over a preview or an invitation.
    func toggleConversationDetails() {
        if details.form != .none {
            closeDetails()
            return
        }
        guard let session, let room = session.shownRoom else {
            return
        }
        switch conversation {
        case .joined, .held: openDetails(of: room, in: session)
        case .invited, .none: return
        }
    }

    /// Space Details… on a space of the shown account (the space menu, [S5]): the space's details sheet.
    package func showSpaceDetails(_ space: RoomId) {
        guard let session else {
            return
        }
        closeDetails()
        openDetails(of: space, in: session, shownOnly: false)
    }

    /// Reads `room`'s facts and opens its details in their form; with `shownOnly`, only while `room` is still shown.
    func openDetails(of room: RoomId, in session: AccountSession, shownOnly: Bool = true) {
        let readers = session.surface.readers
        let user = session.surface.account.userId
        tasks.spawn { [weak self, weak session] in
            let facts = await Self.readDetails(of: room, for: user, readers: readers)
            guard let self, let session, self.session === session, !shownOnly || session.shownRoom == room, let facts else {
                return
            }
            let peer = self.directPeer(of: room, in: session)
            if let peer, !facts.isSpace {
                self.openProfilePanel(of: peer, in: room, facts: facts, session: session)
                return
            }
            let settings = await self.settingsForm(of: room, facts: facts, session: session)
            guard self.session === session, !shownOnly || session.shownRoom == room else {
                return
            }
            self.openSheet(of: room, facts: facts, settings: settings, session: session)
        }
    }

    /// The Settings tab's form (3.13.9): [S18]'s Room Settings over the room's stored settings, where the user may change
    /// something there; nil where the tab is absent or the settings cannot be read.
    private func settingsForm(of room: RoomId, facts: DetailsRoomFacts, session: AccountSession) async -> NSViewController? {
        guard DetailsPlan.settingsTab(facts: facts, account: session.capabilities.current) != nil else {
            return nil
        }
        let forms = session.surface.forms
        let reading = await forms.currentSettings(of: room)
        let joinRules = await forms.joinRules(of: room)
        guard case .settings(let settings) = reading else {
            return nil
        }
        let model = RoomSettingsModel(
            room: room, settings: settings, joinRules: joinRules, editor: forms.settings, capabilities: session.capabilities, time: parts.time)
        return FormHosting.roomSettings(model)
    }

    /// The other person of a one-to-one conversation: a direct conversation of the user and exactly one other member.
    private func directPeer(of room: RoomId, in session: AccountSession) -> UserId? {
        let me = session.surface.account.userId
        guard session.list.displayed.first(where: { $0.id == room })?.directness == .direct, let members = headerFacts?.joinedMembers else {
            return nil
        }
        let others = members.filter { $0 != me }
        return others.count == 1 ? others.first : nil
    }

    /// Opens the details sheet of `room`.
    private func openSheet(of room: RoomId, facts: DetailsRoomFacts, settings: NSViewController?, session: AccountSession) {
        let name = conversationName(of: room, in: session)
        let isGroup = session.list.displayed.first(where: { $0.id == room })?.directness == .direct
        let content = DetailsPlan.sheet(
            name: name, room: room, facts: facts, access: headerFacts?.access ?? .restricted, conversation: conversation, account: session.capabilities.current,
            isGroup: isGroup, members: nil, settingsForm: settings != nil)
        let sheet = DetailsSheetController(content: content, settings: settings) { [weak self] command in
            self?.handleDetails(command, room: room)
        }
        let height = window?.frame.height ?? DetailsMetrics.sheetMaxHeight + DetailsMetrics.sheetWindowMargin
        let sheetWindow = sheet.makeWindow(windowHeight: height)
        details.sheet = sheet
        details.sheetWindow = sheetWindow
        details.room = room
        if !facts.isSpace {
            let model = MemberListModel(
                room: room, reader: session.surface.readers, feed: session.surface.feed, scheduler: scheduler, loading: session.surface.memberLoading)
            let memberFacts = DetailsMemberFacts(
                own: session.surface.account.userId, canInvite: DetailsPlan.canInvite(facts: facts, account: session.capabilities.current),
                capabilities: facts.capabilities)
            details.feed = DetailsMembersFeed(model: model, facts: memberFacts, scheduler: scheduler) { [weak self, weak sheet, weak session] rows in
                guard let self, let sheet, let session else {
                    return
                }
                sheet.showMembers(rows)
                sheet.show(
                    DetailsPlan.sheet(
                        name: name, room: room, facts: facts, access: self.headerFacts?.access ?? .restricted, conversation: self.conversation,
                        account: session.capabilities.current, isGroup: isGroup, members: rows, settingsForm: settings != nil))
            }
        }
        guard case .onScreen = parts.presentation, let window else {
            _ = sheet.view
            sheetWindow.layoutIfNeeded()
            return
        }
        window.beginSheet(sheetWindow)
    }

    /// Opens the profile panel of `peer` for the one-to-one conversation `room` in the right card slot.
    private func openProfilePanel(of peer: UserId, in room: RoomId, facts: DetailsRoomFacts, session: AccountSession) {
        let name = conversationName(of: room, in: session)
        let content = DetailsPlan.profile(
            of: peer, name: name, facts: facts, conversation: conversation, account: session.capabilities.current)
        let panel = ProfilePanelController(content: content, embedsHeader: false) { [weak self] command in
            self?.handleDetails(command, room: room)
        }
        details.panel = panel
        details.room = room
        inspector.show(.profile(peer), controller: panel)
        sideCard.slots.fill(.header, with: panel.headerController)
        split.showRightCard(true)
    }

    /// Closes the open sheet or panel.
    func closeDetails() {
        if let sheetWindow = details.sheetWindow, let window, window.attachedSheet === sheetWindow {
            window.endSheet(sheetWindow)
        }
        details.sheet = nil
        details.sheetWindow = nil
        details.feed = nil
        if details.panel != nil {
            details.panel = nil
            sideCard.slots.clear(.header)
            inspector.clear()
            split.showRightCard(false)
        }
        details.room = nil
    }

    /// The right card takes other content: the profile panel gives up the card's header slot.
    func yieldProfilePanel() {
        guard details.panel != nil else {
            return
        }
        details.panel = nil
        details.room = nil
        sideCard.slots.clear(.header)
    }

    /// Another conversation was selected: the details of the one they belong to close (3.13.3).
    func closeDetailsOfAnotherConversation() {
        guard let room = details.room, session?.shownRoom != room, details.form != .none else {
            return
        }
        if details.sheet != nil, details.sheet?.content.kind != nil, case .space = details.sheet?.content.kind {
            return
        }
        closeDetails()
    }

    /// Does what a control of the details asks.
    func handleDetails(_ command: DetailsCommand, room: RoomId) {
        guard let session, details.room == room else {
            closeDetails()
            return
        }
        switch command {
        case .close:
            closeDetails()
        case .invitePeople:
            presentInvite(to: room)
        case .reportConversation:
            presentReport(.room(room))
        case .leave, .leaveSpace:
            closeDetails()
            perform(.leaveRoom)
        case .favourite:
            togglePin()
        case .notificationLevel(let level):
            if case .joined(let facts) = conversation, case .read(let setting) = facts.alerts, (setting == .muted) != (level == .hidden) {
                toggleAlerts()
            }
        case .verify:
            if let peer = directPeer(of: room, in: session) {
                verify(peer, in: session)
            }
        case .message:
            if let peer = directPeer(of: room, in: session) {
                closeDetails()
                openDirectMessage(with: peer, in: session)
            }
        case .member(let user):
            pushPersonPage(of: user, in: session)
        case .editName, .editTopic:
            details.sheet?.select(.settings)
        case .back, .copyLink, .encryption, .toggle, .forget, .removeFromList, .browseConversations, .addConversations,
            .sharedConversations, .serverAdministration, .call:
            Log.ui.notice("a details control whose action is not wired yet was chosen")
        }
    }

    /// Pushes `user`'s person page inside the sheet (3.13.3).
    private func pushPersonPage(of user: UserId, in session: AccountSession) {
        guard let sheet = details.sheet, let room = details.room else {
            return
        }
        let name = details.feed?.shown?.groups.flatMap(\.members).first { $0.id == user }?.name ?? user.rawValue
        let profile = DetailsPlan.personPage(of: user, name: name, own: session.surface.account.userId, account: session.capabilities.current)
        sheet.push(.person(profile) { [weak self] command in self?.handleDetails(command, room: room) })
    }

    /// The facts the details read in one snapshot; nil when the store cannot be read.
    nonisolated static func readDetails(of room: RoomId, for user: UserId, readers: ReaderPool) async -> DetailsRoomFacts? {
        let facts = RoomFacts(account: user)
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> DetailsRoomFacts in
                let topic = try Self.text("m.room.topic", member: "topic", of: room, facts: facts, in: snapshot)
                let alias = try Self.text("m.room.canonical_alias", member: "alias", of: room, facts: facts, in: snapshot)
                let encryption: DetailsEncryption
                switch try facts.encryption(of: room, in: snapshot) {
                case .encrypted: encryption = .encrypted(historyShared: try facts.historySharing(of: room, in: snapshot) == .sharedWithNewMembers)
                case .unencrypted: encryption = .unencrypted
                case .unknown: encryption = .unknown
                }
                let type = try Self.text("m.room.create", member: "type", of: room, facts: facts, in: snapshot)
                let membership: DetailsMembership
                switch try facts.ownMembership(of: room, in: snapshot) {
                case .known(.joined): membership = .joined
                case .known(.left), .known(.banned): membership = .held
                default: membership = .other
                }
                return DetailsRoomFacts(
                    topic: topic, alias: alias.isEmpty ? nil : alias, encryption: encryption, capabilities: try facts.capabilities(of: room, in: snapshot),
                    isSpace: type == "m.space", membership: membership, joinedCount: try facts.members(of: room, in: snapshot).members.filter { $0.membership == .join }.count)
            }.value
        } catch {
            Log.ui.error("a conversation's details could not be read: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// The string `member` of the room's state `type`, empty when absent.
    nonisolated private static func text(
        _ type: String, member: String, of room: RoomId, facts: RoomFacts, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> String {
        guard case .content(let view) = try facts.state(type, of: room, in: snapshot) else {
            return ""
        }
        return (try? view.decode(String.self, at: JSONKey(member))) ?? ""
    }
}

/// What the details read of a conversation (3.13.2).
nonisolated package struct DetailsRoomFacts: Sendable, Equatable {
    /// The topic, empty without one.
    package let topic: String
    /// The canonical alias, if any.
    package let alias: String?
    /// The conversation's encryption.
    package let encryption: DetailsEncryption
    /// What the user may do in the conversation.
    package let capabilities: RoomCapabilities
    /// Whether the conversation is a space.
    package let isSpace: Bool
    /// The user's own membership.
    package let membership: DetailsMembership
    /// The joined members the store knows.
    package let joinedCount: Int

    /// Facts as read.
    package init(
        topic: String, alias: String?, encryption: DetailsEncryption, capabilities: RoomCapabilities, isSpace: Bool, membership: DetailsMembership,
        joinedCount: Int
    ) {
        self.topic = topic
        self.alias = alias
        self.encryption = encryption
        self.capabilities = capabilities
        self.isSpace = isSpace
        self.membership = membership
        self.joinedCount = joinedCount
    }
}

/// A conversation's encryption as the Encryption row reads it (3.13.15).
nonisolated package enum DetailsEncryption: Sendable, Equatable {
    /// Encrypted; `historyShared` when its history is shared with new members.
    case encrypted(historyShared: Bool)
    /// Not encrypted.
    case unencrypted
    /// Not settled yet: the row waits.
    case unknown
}

/// The user's own membership as the details read it (3.13.17).
nonisolated package enum DetailsMembership: Sendable, Equatable {
    /// Joined.
    case joined
    /// Left or banned: a held conversation.
    case held
    /// Anything else.
    case other
}

/// What the details show for a conversation's facts (3.13.2, 3.13.3), each row under its gate.
@MainActor
package enum DetailsPlan {
    /// The details sheet of `room`.
    package static func sheet(
        name: String, room: RoomId, facts: DetailsRoomFacts, access: StoredRoomAccess, conversation: MenuConversation, account: AccountCapabilities,
        isGroup: Bool, members: DetailsMembersContent?, settingsForm: Bool = true
    ) -> DetailsSheetContent {
        let monogram = AvatarContent.roomMonogram(roomID: room.rawValue, name: name)
        let kind: DetailsSheetKind = facts.isSpace ? .space(monogram) : isGroup ? .group(monogram) : .room(isPublic: access == .anyone)
        let joined = facts.membership == .joined
        let star: HeaderStar
        let notifications: DetailsNotificationLevel?
        switch conversation {
        case .joined(let joinedFacts):
            star = account.availability(of: .tagRoom) == .offered ? (joinedFacts.tags.contains(.favourite) ? .on : .off) : .absent
            let offered = account.availability(of: .setRoomNotificationLevel) == .offered
            switch joinedFacts.alerts {
            case .read(.muted): notifications = offered ? .hidden : nil
            case .read(.alerting), .loading: notifications = offered ? .defaultLevel(.everyMessage) : nil
            }
        case .held, .invited, .none:
            star = .absent
            notifications = nil
        }
        let membersTab = facts.isSpace ? nil : DetailsMembersTab(count: members?.count ?? 0, requests: members?.requests ?? 0)
        return DetailsSheetContent(
            title: name, kind: kind, notEncrypted: !facts.isSpace && facts.encryption == .unencrypted, star: facts.isSpace ? .absent : star,
            notifications: facts.isSpace ? nil : notifications, members: membersTab, settings: settingsForm ? settingsTab(facts: facts, account: account) : nil,
            about: facts.isSpace ? spaceCards(name: name, room: room, facts: facts, account: account) : groupCards(name: name, room: room, facts: facts, joined: joined, account: account))
    }

    /// The Settings tab: present when the user may change at least one thing there (3.13.9).
    static func settingsTab(facts: DetailsRoomFacts, account: AccountCapabilities) -> DetailsSettingsTab? {
        guard facts.membership == .joined, account.availability(of: .changeRoomSettings) == .offered else {
            return nil
        }
        let types = [
            "m.room.name", "m.room.topic", "m.room.avatar", "m.room.join_rules", "m.room.history_visibility", "m.room.encryption", "m.room.guest_access",
            "m.room.power_levels", "m.room.canonical_alias",
        ]
        return types.contains { allowed(facts.capabilities, $0) } ? .plain : nil
    }

    /// Whether the user may send state `type` with the empty state key.
    static func allowed(_ capabilities: RoomCapabilities, _ type: String) -> Bool {
        guard let eventType = try? EventType(type) else {
            return false
        }
        return capabilities.sendState(eventType, stateKey: "") == .allowed
    }

    /// Whether Add People and Invite People… show: the user's power reaches the `invite` level.
    package static func canInvite(facts: DetailsRoomFacts, account: AccountCapabilities) -> Bool {
        facts.membership == .joined && account.availability(of: .invite) == .offered && facts.capabilities.invite(.notAMember) == .allowed
    }

    /// The About tab of a room or group (3.13.2): identity, encryption, preferences, report, leave.
    static func groupCards(name: String, room: RoomId, facts: DetailsRoomFacts, joined: Bool, account: AccountCapabilities) -> [DetailsCard] {
        var cards = [DetailsCard(rows: identityRows(name: name, room: room, facts: facts, joined: joined, account: account))]
        if let encryption = encryptionRow(facts.encryption) {
            cards.append(DetailsCard(rows: [encryption]))
        }
        var preferences: [DetailsRow] = []
        if joined, account.availability(of: .receiptsAndTyping) == .offered {
            preferences.append(.toggle(title: L10n.detailsSendReadReceipts(), isOn: true, toggle: .readReceipts))
        }
        preferences.append(.toggle(title: L10n.detailsShowJoinsAndLeaves(), isOn: true, toggle: .showJoinsAndLeaves))
        cards.append(DetailsCard(rows: preferences))
        if reportsRooms(account) {
            cards.append(DetailsCard(rows: [.action(title: L10n.detailsReportConversation(), symbol: nil, isDestructive: false, command: .reportConversation)]))
        }
        if joined {
            cards.append(DetailsCard(rows: [.action(title: L10n.detailsLeave(), symbol: nil, isDestructive: true, command: .leave)]))
        } else if facts.membership == .held, account.availability(of: .forget) == .offered {
            cards.append(DetailsCard(rows: [.action(title: L10n.detailsForget(), symbol: nil, isDestructive: true, command: .forget)]))
        }
        return cards
    }

    /// The About tab of a space (3.13.2).
    static func spaceCards(name: String, room: RoomId, facts: DetailsRoomFacts, account: AccountCapabilities) -> [DetailsCard] {
        let joined = facts.membership == .joined
        let members = DetailsRow.staticValue(symbol: nil, title: L10n.detailsMembersRow(), value: facts.joinedCount.formatted())
        var cards = [DetailsCard(rows: identityRows(name: name, room: room, facts: facts, joined: joined, account: account) + [members])]
        var actions: [DetailsRow] = []
        if account.availability(of: .browseSpace) == .offered {
            actions.append(.disclosure(DetailsDisclosureRow(title: L10n.detailsBrowseConversations(), command: .browseConversations)))
        }
        if canInvite(facts: facts, account: account) {
            actions.append(.action(title: L10n.detailsInvitePeople(), symbol: nil, isDestructive: false, command: .invitePeople))
        }
        if joined, allowed(facts.capabilities, "m.space.child") {
            actions.append(.action(title: L10n.detailsAddConversations(), symbol: nil, isDestructive: false, command: .addConversations))
        }
        if !actions.isEmpty {
            cards.append(DetailsCard(rows: actions))
        }
        if joined {
            cards.append(DetailsCard(rows: [.action(title: L10n.detailsLeaveSpace(), symbol: nil, isDestructive: true, command: .leaveSpace)]))
        }
        return cards
    }

    /// The identity card's rows: Name, Topic and Address, each under its gate.
    static func identityRows(name: String, room: RoomId, facts: DetailsRoomFacts, joined: Bool, account: AccountCapabilities) -> [DetailsRow] {
        let edits = joined && account.availability(of: .changeRoomSettings) == .offered
        let editName = edits && (allowed(facts.capabilities, "m.room.name") || allowed(facts.capabilities, "m.room.avatar"))
        let editTopic = edits && allowed(facts.capabilities, "m.room.topic")
        var rows: [DetailsRow] = [
            .label(
                DetailsLabelRow(
                    label: L10n.detailsName(), value: name, avatar: .roomMonogram(roomID: room.rawValue, name: name),
                    link: editName ? DetailsLink(title: L10n.detailsEdit(), command: .editName) : nil))
        ]
        if !facts.topic.isEmpty {
            rows.append(
                .label(DetailsLabelRow(label: L10n.detailsTopic(), value: facts.topic, link: editTopic ? DetailsLink(title: L10n.detailsEdit(), command: .editTopic) : nil)))
        } else if editTopic {
            rows.append(
                .label(
                    DetailsLabelRow(
                        label: L10n.detailsTopic(), value: L10n.detailsAddTopic(), isPlaceholder: true, link: DetailsLink(title: L10n.detailsEdit(), command: .editTopic))))
        }
        if let alias = facts.alias {
            rows.append(.label(DetailsLabelRow(label: L10n.detailsAddress(), value: alias, link: DetailsLink(title: L10n.detailsCopyLink(), command: .copyLink))))
        }
        return rows
    }

    /// The Encryption row (3.13.15): a static "Not encrypted" row, or the "Encrypted" disclosure with the shared-history
    /// subtitle; nothing while the encryption is not settled.
    static func encryptionRow(_ encryption: DetailsEncryption) -> DetailsRow? {
        switch encryption {
        case .encrypted(let shared):
            .disclosure(
                DetailsDisclosureRow(
                    symbol: .checkmarkShield, title: L10n.detailsEncrypted(), subtitle: shared ? L10n.detailsHistoryShared() : nil, command: .encryption))
        case .unencrypted:
            .staticValue(symbol: .shieldSlash, title: L10n.detailsNotEncrypted(), value: nil)
        case .unknown:
            nil
        }
    }

    /// Whether Report Conversation… shows: a full account on a server advertising v1.13 (3.13.10).
    static func reportsRooms(_ account: AccountCapabilities) -> Bool {
        guard account.availability(of: .report) == .offered, case .known(let versions) = account.versions else {
            return false
        }
        return versions.advertises(atLeast: MatrixVersion(major: 1, minor: 13))
    }

    /// The profile panel of the one-to-one conversation with `peer` (3.13.3, the Person kind).
    package static func profile(
        of peer: UserId, name: String, facts: DetailsRoomFacts, conversation: MenuConversation, account: AccountCapabilities
    ) -> ProfileContent {
        let joined = facts.membership == .joined
        var conversationRows: [DetailsRow] = []
        if joined, account.availability(of: .setRoomNotificationLevel) == .offered {
            let level: DetailsNotificationLevel
            if case .joined(let joinedFacts) = conversation, case .read(.muted) = joinedFacts.alerts {
                level = .hidden
            } else {
                level = .defaultLevel(.everyMessage)
            }
            conversationRows.append(
                .notificationLevel(
                    title: L10n.detailsNotifications(), level: level, menu: DetailsNotificationMenu(defaultLevel: .everyMessage, hideKeepsMentions: true)))
        }
        if joined, account.availability(of: .receiptsAndTyping) == .offered {
            conversationRows.append(.toggle(title: L10n.detailsSendReadReceipts(), isOn: true, toggle: .readReceipts))
        }
        if let encryption = encryptionRow(facts.encryption) {
            conversationRows.append(encryption)
        }
        var cards: [DetailsCard] = []
        if !conversationRows.isEmpty {
            cards.append(DetailsCard(caption: L10n.detailsThisConversation(), rows: conversationRows))
        }
        cards += personCards(name: name, account: account)
        if joined {
            cards.append(DetailsCard(rows: [.action(title: L10n.detailsLeave(), symbol: nil, isDestructive: true, command: .leave)]))
        } else if facts.membership == .held, account.availability(of: .forget) == .offered {
            cards.append(DetailsCard(rows: [.action(title: L10n.detailsForget(), symbol: nil, isDestructive: true, command: .forget)]))
        }
        var buttons: [ProfileButton] = []
        if case .joined = conversation, account.availability(of: .placeCall) == .offered {
            buttons.append(.call)
        }
        buttons.append(.overflow)
        return ProfileContent(
            context: .person(name), photo: .personMonogram(userID: peer.rawValue, name: name), name: name, userID: peer.rawValue, isVerified: false,
            presence: nil, status: nil, localTime: nil, buttons: buttons, cards: cards)
    }

    /// The person rows every profile of another person holds: Verify and Shared Conversations.
    static func personCards(name: String, account: AccountCapabilities) -> [DetailsCard] {
        var rows: [DetailsRow] = [.action(title: L10n.detailsVerifyPerson(name: UserText(name)), symbol: .personBadgeShieldCheckmark, isDestructive: false, command: .verify)]
        if account.availability(of: .mutualRooms) != .needsFullAccount {
            rows.append(.disclosure(DetailsDisclosureRow(title: L10n.detailsSharedConversations(), command: .sharedConversations)))
        }
        return [DetailsCard(rows: rows)]
    }

    /// The person page of `user` pushed from the Members tab (3.13.3): no conversation rows; Message first; the user's
    /// own page holds the identity alone.
    package static func personPage(of user: UserId, name: String, own: UserId, account: AccountCapabilities) -> ProfileContent {
        let isOwn = user == own
        return ProfileContent(
            context: nil, photo: .personMonogram(userID: user.rawValue, name: name), name: name, userID: user.rawValue, isVerified: false, presence: nil,
            status: nil, localTime: nil, buttons: isOwn ? [] : [.message, .overflow], cards: isOwn ? [] : personCards(name: name, account: account))
    }
}
