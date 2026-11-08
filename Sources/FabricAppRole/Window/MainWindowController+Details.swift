package import AppKit
package import FabricAccount
package import FabricCore
internal import FabricAPI
internal import FabricE2EE
internal import FabricJSON
internal import FabricMedia
package import FabricNotify
internal import FabricPresentation
internal import FabricProtocol
internal import FabricStore
internal import FabricStrings
package import FabricSync
package import FabricUI

/// The details the window has open (DESIGN.md 3.13.1): the details sheet of a room, group or space with its window
/// and its member feed, or the profile panel of a one-to-one conversation in the right card slot; the facts they show,
/// followed at every commit of the account's feed (`DetailsWatch`), and the photos they asked for.
///
/// An open reads the store before it shows anything, so it holds a ticket: a later open or a close takes a new one, and
/// a read that ends under an older ticket shows nothing. So a second ⌥⌘I while the first open reads closes instead of
/// opening a second sheet the window would queue behind the first.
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
    /// The conversation whose details are being read before they open, if any.
    package internal(set) var opening: RoomId?
    /// The facts the open details show, as last read.
    package internal(set) var facts: DetailsRoomFacts?
    /// The ticket of the latest open or close.
    var ticket = 0
    /// Follows the facts while details are open.
    var watch: DetailsWatch?
    /// The person page shown in the sheet, whose photo arrives after it is pushed.
    weak var personPage: ProfileBodyView?
    /// The full-resolution photos of the panel and the person page.
    var profilePhotos: ProfilePhotoImages?
    /// The photos delivered so far: the room's avatar crop and the people's full photos.
    var images: [DetailsPhotoKey: CGImage] = [:]
    /// The photos asked for.
    var requested: Set<DetailsPhotoKey> = []
    /// The photo subscriptions, each with the source to release it to.
    var photoTokens: [(any RoomAvatarImages, MediaInterestToken)] = []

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
        if details.form != .none || details.opening != nil {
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
    /// Whatever was open closes first; the open holds a ticket, and shows nothing once a later open or a close took
    /// another.
    func openDetails(of room: RoomId, in session: AccountSession, shownOnly: Bool = true) {
        closeDetails()
        let ticket = details.ticket
        details.opening = room
        let readers = session.surface.readers
        let user = session.surface.account.userId
        tasks.spawn { [weak self, weak session] in
            let facts = await Self.readDetails(of: room, for: user, readers: readers)
            guard let self, self.details.ticket == ticket else {
                return
            }
            guard let session, self.session === session, !shownOnly || session.shownRoom == room, let facts else {
                self.details.opening = nil
                return
            }
            let peer = self.directPeer(of: room, in: session)
            if let peer, !facts.isSpace {
                self.details.opening = nil
                self.openProfilePanel(of: peer, in: room, facts: facts, session: session)
                return
            }
            let settings = await self.settingsForm(of: room, facts: facts, session: session)
            guard self.details.ticket == ticket else {
                return
            }
            self.details.opening = nil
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

    /// The name the details show for `room`: the list's title for it, or its ID until the list has it.
    func detailsName(of room: RoomId, in session: AccountSession) -> String {
        guard let item = session.list.displayed.first(where: { $0.id == room }) else {
            return room.rawValue
        }
        return RoomListText.title(item.title, locale: parts.locale)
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
        details.room = room
        details.facts = facts
        let sheet = DetailsSheetController(content: sheetContent(of: room, facts: facts, members: nil, settings: settings != nil, in: session), settings: settings) {
            [weak self] command in
            self?.handleDetails(command, room: room)
        }
        let height = window?.frame.height ?? DetailsMetrics.sheetMaxHeight + DetailsMetrics.sheetWindowMargin
        let sheetWindow = sheet.makeWindow(windowHeight: height)
        details.sheet = sheet
        details.sheetWindow = sheetWindow
        sheet.members.avatars = session.avatars
        if !facts.isSpace {
            let model = MemberListModel(
                room: room, reader: session.surface.readers, feed: session.surface.feed, scheduler: scheduler, loading: session.surface.memberLoading)
            let feed = DetailsMembersFeed(model: model, facts: memberFacts(facts, in: session), scheduler: scheduler) { [weak self, weak sheet, weak session] rows in
                guard let self, let sheet, let session, let facts = self.details.facts else {
                    return
                }
                sheet.showMembers(rows)
                sheet.show(self.sheetContent(of: room, facts: facts, members: rows, settings: sheet.settings != nil, in: session))
            }
            sheet.members.onNearEnd = { [weak feed] in feed?.loadMore() }
            details.feed = feed
        }
        requestRoomPhoto(facts, in: session)
        details.watch = DetailsWatch(session: session, room: room, first: facts) { [weak self] facts in
            self?.detailsChanged(facts)
        }
        guard case .onScreen = parts.presentation, let window else {
            _ = sheet.view
            sheetWindow.layoutIfNeeded()
            return
        }
        window.beginSheet(sheetWindow)
    }

    /// The sheet's content for `facts`, with the room's photo once it arrived.
    private func sheetContent(of room: RoomId, facts: DetailsRoomFacts, members: DetailsMembersContent?, settings: Bool, in session: AccountSession)
        -> DetailsSheetContent
    {
        let isGroup = session.list.displayed.first(where: { $0.id == room })?.directness == .direct
        let photo = facts.avatar.flatMap { details.images[DetailsPhotoKey(uri: $0, size: .crop)] }
        return DetailsPlan.sheet(
            name: detailsName(of: room, in: session), room: room, facts: facts, access: headerFacts?.access ?? .restricted,
            account: session.capabilities.current, isGroup: isGroup, members: members, settingsForm: settings, photo: photo)
    }

    /// What the Members tab reads besides the members, from `facts`.
    private func memberFacts(_ facts: DetailsRoomFacts, in session: AccountSession) -> DetailsMemberFacts {
        DetailsMemberFacts(
            own: session.surface.account.userId, canInvite: DetailsPlan.canInvite(facts: facts, account: session.capabilities.current),
            capabilities: facts.capabilities)
    }

    /// Opens the profile panel of `peer` for the one-to-one conversation `room` in the right card slot.
    private func openProfilePanel(of peer: UserId, in room: RoomId, facts: DetailsRoomFacts, session: AccountSession) {
        details.room = room
        details.facts = facts
        let panel = ProfilePanelController(content: panelContent(of: peer, in: room, facts: facts, session: session), embedsHeader: false) {
            [weak self] command in
            self?.handleDetails(command, room: room)
        }
        details.panel = panel
        inspector.show(.profile(peer), controller: panel)
        sideCard.slots.fill(.header, with: panel.headerController)
        split.showRightCard(true)
        if let photo = facts.peer?.avatar {
            requestProfilePhoto(photo, in: session)
        }
        details.watch = DetailsWatch(session: session, room: room, first: facts) { [weak self] facts in
            self?.detailsChanged(facts)
        }
    }

    /// The panel's content for `facts`, with the person's photo once it arrived.
    private func panelContent(of peer: UserId, in room: RoomId, facts: DetailsRoomFacts, session: AccountSession) -> ProfileContent {
        let photo = facts.peer?.avatar.flatMap { details.images[DetailsPhotoKey(uri: $0, size: .full)] }
        return DetailsPlan.profile(of: peer, name: detailsName(of: room, in: session), facts: facts, account: session.capabilities.current, photo: photo)
    }

    /// The open details' facts changed (a commit: the favourite, the notification level, the room's power or name): the
    /// sheet's pills and cards, the Members tab's roles and gates, or the panel follow.
    private func detailsChanged(_ facts: DetailsRoomFacts) {
        guard let session, let room = details.room else {
            return
        }
        details.facts = facts
        if let sheet = details.sheet {
            details.feed?.facts = memberFacts(facts, in: session)
            sheet.show(sheetContent(of: room, facts: facts, members: details.feed?.shown, settings: sheet.settings != nil, in: session))
            requestRoomPhoto(facts, in: session)
        }
        if let panel = details.panel, let peer = directPeer(of: room, in: session) {
            panel.show(panelContent(of: peer, in: room, facts: facts, session: session))
            if let photo = facts.peer?.avatar {
                requestProfilePhoto(photo, in: session)
            }
        }
    }

    /// Asks for the room's avatar at the Name row's size, unless it is already here.
    private func requestRoomPhoto(_ facts: DetailsRoomFacts, in session: AccountSession) {
        guard let uri = facts.avatar else {
            return
        }
        requestPhoto(DetailsPhotoKey(uri: uri, size: .crop), from: session.avatars, pixels: DetailsMetrics.identityAvatar)
    }

    /// Asks for a person's full photo at the profile photo's size, unless it is already here.
    private func requestProfilePhoto(_ uri: MxcUri, in session: AccountSession) {
        let photos = details.profilePhotos ?? ProfilePhotoImages(repository: session.surface.media.repository)
        details.profilePhotos = photos
        requestPhoto(DetailsPhotoKey(uri: uri, size: .full), from: photos, pixels: DetailsMetrics.photoMaximum)
    }

    /// Subscribes to `key`'s image at `side` points from `source`; each delivery is kept and shown in the details open.
    private func requestPhoto(_ key: DetailsPhotoKey, from source: any RoomAvatarImages, pixels side: CGFloat) {
        guard let room = details.room, details.requested.insert(key).inserted else {
            return
        }
        let pixels = Int((side * (window?.backingScaleFactor ?? 2)).rounded(.up))
        let token = source.subscribe(key.uri, pixels: pixels) { [weak self] image in
            guard let self, self.details.room == room else {
                return
            }
            self.details.images[key] = image
            self.photoArrived()
        }
        details.photoTokens.append((source, token))
    }

    /// A photo arrived: the details showing it are drawn again.
    private func photoArrived() {
        guard let session, let room = details.room, let facts = details.facts else {
            return
        }
        if let sheet = details.sheet {
            sheet.show(sheetContent(of: room, facts: facts, members: details.feed?.shown, settings: sheet.settings != nil, in: session))
        }
        if let panel = details.panel, let peer = directPeer(of: room, in: session) {
            panel.show(panelContent(of: peer, in: room, facts: facts, session: session))
        }
        if let page = details.personPage, let user = try? UserId(page.content.userID),
            let photo = details.feed?.shown?.groups.flatMap(\.members).first(where: { $0.id == user })?.photo,
            let image = details.images[DetailsPhotoKey(uri: photo, size: .full)]
        {
            page.show(page.content.with(photo: .photo(image)))
        }
    }

    /// Closes the open sheet or panel, and gives up an open still reading.
    func closeDetails() {
        details.ticket &+= 1
        details.opening = nil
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
        endDetails()
    }

    /// Ends what the open details followed: the watch, the photos, the facts.
    private func endDetails() {
        details.room = nil
        details.facts = nil
        details.watch = nil
        details.personPage = nil
        for (source, token) in details.photoTokens {
            source.release(token)
        }
        details.photoTokens = []
        details.images = [:]
        details.requested = []
    }

    /// The right card takes other content: the profile panel gives up the card's header slot.
    func yieldProfilePanel() {
        guard details.panel != nil else {
            return
        }
        details.panel = nil
        sideCard.slots.clear(.header)
        endDetails()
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

    /// Does what a control of the details asks; `person` is the person page's person, whose Message and Verify act on
    /// them rather than on the conversation's.
    func handleDetails(_ command: DetailsCommand, room: RoomId, person: UserId? = nil) {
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
            confirmLeave(room, of: session)
        case .favourite:
            if session.shownRoom == room {
                togglePin()
            }
        case .notificationLevel(let level):
            chooseNotificationLevel(level, of: room, in: session)
        case .verify:
            if let peer = person ?? directPeer(of: room, in: session) {
                if details.sheet != nil {
                    closeDetails()
                }
                verify(peer, in: session)
            }
        case .message:
            if let peer = person ?? directPeer(of: room, in: session) {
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

    /// Writes the notification level chosen from the pill's menu or the Person kind's pop-up (3.13.4) for `room`: the
    /// default removes the room's rules, Notify for Every Message writes the notifying room rule, Hide Alerts the
    /// override; the level the room is at already writes nothing. The pill and the checkmark move on the echo.
    private func chooseNotificationLevel(_ level: DetailsNotificationLevel, of room: RoomId, in session: AccountSession) {
        guard let state = details.facts?.notifications, DetailsPlan.notifications(state).level != level else {
            return
        }
        let setting = DetailsPlan.setting(for: level)
        let alerts = session.alerts
        tasks.spawn {
            if case .failed(let failure) = await alerts.apply(.rule(.room(room, setting))) {
                Log.ui.error("a notification level could not be recorded: \(String(describing: failure), privacy: .public)")
            }
        }
    }

    /// Pushes `user`'s person page inside the sheet (3.13.3); its Message and Verify act on `user`.
    private func pushPersonPage(of user: UserId, in session: AccountSession) {
        guard let sheet = details.sheet, let room = details.room else {
            return
        }
        let member = details.feed?.shown?.groups.flatMap(\.members).first { $0.id == user }
        let photo = member?.photo.flatMap { details.images[DetailsPhotoKey(uri: $0, size: .full)] }
        let profile = DetailsPlan.personPage(
            of: user, name: member?.name ?? user.rawValue, own: session.surface.account.userId, account: session.capabilities.current, photo: photo)
        let page = DetailsPage.person(profile) { [weak self] command in self?.handleDetails(command, room: room, person: user) }
        details.personPage = page.profile
        sheet.push(page)
        if let uri = member?.photo {
            requestProfilePhoto(uri, in: session)
        }
    }

    /// The facts the details read in one snapshot; nil when the store cannot be read.
    nonisolated static func readDetails(of room: RoomId, for user: UserId, readers: ReaderPool) async -> DetailsRoomFacts? {
        let facts = RoomFacts(account: user)
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> DetailsRoomFacts in
                let members = try facts.members(of: room, in: snapshot).members
                let others = members.filter { $0.membership == .join && $0.user != user }
                let peer: DetailsPeer? = try others.count == 1 ? Self.peer(others[0].user, of: room, facts: facts, in: snapshot) : nil
                let avatar = try Self.text("m.room.avatar", member: "url", of: room, facts: facts, in: snapshot)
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
                    isSpace: type == "m.space", membership: membership, joinedCount: members.filter { $0.membership == .join }.count,
                    favourite: try ConversationMenuReads.tags(of: room, in: snapshot).contains(.favourite),
                    notifications: try NotificationRulesReading.room(room, of: user, in: snapshot), avatar: try? MxcUri(avatar), peer: peer)
            }.value
        } catch {
            Log.ui.error("a conversation's details could not be read: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// The other person of a two-member conversation: their member event's avatar.
    nonisolated private static func peer(_ user: UserId, of room: RoomId, facts: RoomFacts, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> DetailsPeer
    {
        guard case .content(let view) = try facts.state("m.room.member", stateKey: user.rawValue, of: room, in: snapshot) else {
            return DetailsPeer(user: user, avatar: nil)
        }
        let url = (try? view.decode(String.self, at: JSONKey("avatar_url"))) ?? ""
        return DetailsPeer(user: user, avatar: try? MxcUri(url))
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
    /// Whether the conversation carries the `m.favourite` tag.
    package let favourite: Bool
    /// The conversation's notification state from the account's push rules (3.13.4).
    package let notifications: RoomNotificationState?
    /// The room's avatar (`m.room.avatar`), if any.
    package let avatar: MxcUri?
    /// The other person, where the user and exactly one other person are joined.
    package let peer: DetailsPeer?

    /// Facts as read.
    package init(
        topic: String, alias: String?, encryption: DetailsEncryption, capabilities: RoomCapabilities, isSpace: Bool, membership: DetailsMembership,
        joinedCount: Int, favourite: Bool = false, notifications: RoomNotificationState? = nil, avatar: MxcUri? = nil, peer: DetailsPeer? = nil
    ) {
        self.topic = topic
        self.alias = alias
        self.encryption = encryption
        self.capabilities = capabilities
        self.isSpace = isSpace
        self.membership = membership
        self.joinedCount = joinedCount
        self.favourite = favourite
        self.notifications = notifications
        self.avatar = avatar
        self.peer = peer
    }
}

/// The other person of a two-member conversation, as the profile panel shows them.
nonisolated package struct DetailsPeer: Sendable, Equatable {
    /// The person.
    package let user: UserId
    /// Their member event's avatar, if any.
    package let avatar: MxcUri?

    /// A peer of these parts.
    package init(user: UserId, avatar: MxcUri?) {
        self.user = user
        self.avatar = avatar
    }
}

/// A photo the details asked for: an avatar at the crop the Name row draws, or a person's full photo.
nonisolated struct DetailsPhotoKey: Hashable {
    /// Which size.
    enum Size: Hashable {
        /// The 96-pixel crop.
        case crop
        /// The original image.
        case full
    }

    /// The avatar.
    let uri: MxcUri
    /// Its size.
    let size: Size
}

/// Follows the open details' facts: reads them again at every commit of the account's feed and hands each reading that
/// differs from the last to `changed`, so the favourite and notification pills, the cards' gates and the Members tab's
/// roles move on the echo of a change, made here or on another device (3.13.4). It reads once at once too, for a commit
/// between the open's read and the subscription.
@MainActor
final class DetailsWatch {
    /// The reads.
    private let tasks = ModelTasks()

    /// Follows `room` of `session`, whose facts were `first` when the details opened.
    init(session: AccountSession, room: RoomId, first: DetailsRoomFacts, changed: @escaping @MainActor (DetailsRoomFacts) -> Void) {
        let commits = session.surface.feed.subscribeToEveryCommit()
        let readers = session.surface.readers
        let user = session.surface.account.userId
        tasks.spawn {
            var last = first
            var wakeups = commits.wakeups.makeAsyncIterator()
            repeat {
                _ = commits.drain()
                if let facts = await MainWindowController.readDetails(of: room, for: user, readers: readers), facts != last {
                    last = facts
                    changed(facts)
                }
            } while await wakeups.next() != nil
        }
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
    /// The details sheet of `room`, its avatar `photo` once it arrived.
    package static func sheet(
        name: String, room: RoomId, facts: DetailsRoomFacts, access: StoredRoomAccess, account: AccountCapabilities, isGroup: Bool,
        members: DetailsMembersContent?, settingsForm: Bool = true, photo: CGImage? = nil
    ) -> DetailsSheetContent {
        let face = photo.map(AvatarContent.photo) ?? AvatarContent.roomMonogram(roomID: room.rawValue, name: name)
        let kind: DetailsSheetKind = facts.isSpace ? .space(face) : isGroup ? .group(face) : .room(isPublic: access == .anyone)
        let joined = facts.membership == .joined
        let star: HeaderStar = joined && !facts.isSpace && account.availability(of: .tagRoom) == .offered ? (facts.favourite ? .on : .off) : .absent
        let level = facts.notifications.map(notifications)
        let notifies = joined && !facts.isSpace && account.availability(of: .setRoomNotificationLevel) == .offered
        let membersTab = facts.isSpace ? nil : DetailsMembersTab(count: members?.count ?? 0, requests: members?.requests ?? 0)
        let about =
            facts.isSpace
            ? spaceCards(name: name, room: room, facts: facts, account: account, photo: photo)
            : groupCards(name: name, room: room, facts: facts, joined: joined, account: account, photo: photo)
        return DetailsSheetContent(
            title: name, kind: kind, notEncrypted: !facts.isSpace && facts.encryption == .unencrypted, star: star,
            notifications: notifies ? (level?.level ?? .defaultLevel(.everyMessage)) : nil, notificationMenu: notifies ? level?.menu : nil, members: membersTab,
            settings: settingsForm ? settingsTab(facts: facts, account: account) : nil, about: about)
    }

    /// The level in effect and the menu of a room in `state` (3.13.4): the default level named after the room's
    /// default; Notify for Every Message where a notifying room rule lifts a mentions-only default; Hide Alerts under
    /// the override or a room rule without `notify`. Hide Alerts says mentions still notify only while the room carries
    /// that room rule; chosen now it writes the override, which silences everything, since "Notify me when my name is
    /// mentioned" ([S24]) is not offered yet.
    package static func notifications(_ state: RoomNotificationState) -> (level: DetailsNotificationLevel, menu: DetailsNotificationMenu) {
        let base: DetailsDefaultLevel = state.defaultLevel == .everyMessage ? .everyMessage : .mentionsAndKeywords
        let level: DetailsNotificationLevel
        switch state.setting {
        case .defaultSetting: level = .defaultLevel(base)
        case .allMessages: level = base == .mentionsAndKeywords ? .everyMessage : .defaultLevel(base)
        case .mentionsAndKeywords, .mute: level = .hidden
        }
        return (level, DetailsNotificationMenu(defaultLevel: base, hideKeepsMentions: state.setting == .mentionsAndKeywords))
    }

    /// The setting a level of the menu writes.
    package static func setting(for level: DetailsNotificationLevel) -> RoomNotificationSetting {
        switch level {
        case .defaultLevel: .defaultSetting
        case .everyMessage: .allMessages
        case .hidden: .mute
        }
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
    static func groupCards(name: String, room: RoomId, facts: DetailsRoomFacts, joined: Bool, account: AccountCapabilities, photo: CGImage? = nil)
        -> [DetailsCard]
    {
        var cards = [DetailsCard(rows: identityRows(name: name, room: room, facts: facts, joined: joined, account: account, photo: photo))]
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
    static func spaceCards(name: String, room: RoomId, facts: DetailsRoomFacts, account: AccountCapabilities, photo: CGImage? = nil) -> [DetailsCard] {
        let joined = facts.membership == .joined
        let members = DetailsRow.staticValue(symbol: nil, title: L10n.detailsMembersRow(), value: facts.joinedCount.formatted())
        var cards = [DetailsCard(rows: identityRows(name: name, room: room, facts: facts, joined: joined, account: account, photo: photo) + [members])]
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

    /// The identity card's rows: Name (with the room's photo, or its monogram without one), Topic and Address, each under
    /// its gate.
    static func identityRows(name: String, room: RoomId, facts: DetailsRoomFacts, joined: Bool, account: AccountCapabilities, photo: CGImage? = nil)
        -> [DetailsRow]
    {
        let edits = joined && account.availability(of: .changeRoomSettings) == .offered
        let editName = edits && (allowed(facts.capabilities, "m.room.name") || allowed(facts.capabilities, "m.room.avatar"))
        let editTopic = edits && allowed(facts.capabilities, "m.room.topic")
        var rows: [DetailsRow] = [
            .label(
                DetailsLabelRow(
                    label: L10n.detailsName(), value: name, avatar: photo.map(AvatarContent.photo) ?? .roomMonogram(roomID: room.rawValue, name: name),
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

    /// The profile panel of the one-to-one conversation with `peer` (3.13.3, the Person kind), their full `photo` once it
    /// arrived.
    package static func profile(of peer: UserId, name: String, facts: DetailsRoomFacts, account: AccountCapabilities, photo: CGImage? = nil) -> ProfileContent {
        let joined = facts.membership == .joined
        var conversationRows: [DetailsRow] = []
        if joined, account.availability(of: .setRoomNotificationLevel) == .offered {
            let shown = facts.notifications.map(notifications) ?? (.defaultLevel(.everyMessage), DetailsNotificationMenu(implying: .defaultLevel(.everyMessage)))
            conversationRows.append(.notificationLevel(title: L10n.detailsNotifications(), level: shown.level, menu: shown.menu))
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
        if joined, account.availability(of: .placeCall) == .offered {
            buttons.append(.call)
        }
        buttons.append(.overflow)
        return ProfileContent(
            context: .person(name), photo: photo.map(AvatarContent.photo) ?? .personMonogram(userID: peer.rawValue, name: name), name: name,
            userID: peer.rawValue, isVerified: false, presence: nil, status: nil, localTime: nil, buttons: buttons, cards: cards)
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
    package static func personPage(of user: UserId, name: String, own: UserId, account: AccountCapabilities, photo: CGImage? = nil) -> ProfileContent {
        let isOwn = user == own
        return ProfileContent(
            context: nil, photo: photo.map(AvatarContent.photo) ?? .personMonogram(userID: user.rawValue, name: name), name: name, userID: user.rawValue,
            isVerified: false, presence: nil, status: nil, localTime: nil, buttons: isOwn ? [] : [.message, .overflow],
            cards: isOwn ? [] : personCards(name: name, account: account))
    }
}
