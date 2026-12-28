internal import AppKit
internal import FabricAPI
internal import FabricAccount
internal import FabricComponents
internal import FabricCore
internal import FabricE2EE
internal import FabricNotify
internal import FabricPresentation
internal import FabricProtocol
internal import FabricRichText
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import FabricWork

/// What the controls of the details do (DESIGN.md 3.13): each command of the sheet, the panel and the pages pushed over
/// them, the person menus of the panel and the person page, and the pages themselves (Encryption, Shared Conversations,
/// Add Conversations).
extension MainWindowController {
    /// Does what a control of the details asks; `person` is the person page's person, whose Message, Verify, Shared
    /// Conversations and menu act on them rather than on the conversation's.
    func handleDetails(_ command: DetailsCommand, room: RoomId, person: UserId? = nil) {
        guard let session, details.room == room else {
            closeDetails()
            return
        }
        let peer = person ?? details.facts.flatMap(Self.directPeer(of:))
        switch command {
        case .close:
            closeDetailsOrRightCard()
        case .back:
            details.panel?.pop()
        case .invitePeople:
            presentInvite(to: room)
        case .reportConversation:
            presentReport(.room(room))
        case .leave, .leaveSpace:
            closeDetails()
            confirmLeave(room, of: session)
        case .forget:
            let name = detailsName(of: room, facts: details.facts, in: session)
            closeDetails()
            confirmForget(room, named: name, in: session)
        case .favourite:
            if session.shownRoom == room {
                togglePin()
            }
        case .notificationLevel(let level):
            chooseNotificationLevel(level, of: room, in: session)
        case .toggle(let which, let isOn):
            turn(which, to: isOn, of: room, in: session)
        case .copyLink:
            copyLink(of: room)
        case .copyRoomID:
            copy(room.rawValue)
        case .encryption:
            pushEncryptionPage(of: room, in: session)
        case .activityLines:
            presentActivityLines(of: room, in: session)
        case .keySharing(let sharing):
            chooseKeySharing(sharing, of: room, in: session)
        case .verify:
            if let person, details.personPage?.content.userID == person.rawValue, details.personPage?.content.serverUnavailable == true {
                return
            }
            if let peer {
                if details.sheet != nil {
                    closeDetails()
                }
                verify(peer, name: personName(of: peer), in: session)
            }
        case .message:
            if let peer {
                closeDetails()
                openDirectMessage(with: peer, in: session)
            }
        case .call:
            if session.shownRoom == room {
                pressCall()
            }
        case .setStatus:
            closeDetails()
            openStatusSettings(nil)
        case .editOwnProfile:
            closeDetails()
            openSettings(.account(session.surface.key, tab: .accountInformation))
        case .member(let user):
            pushPersonPage(of: user, in: session)
        case .approveRequest(let user):
            approveRequest(of: user, in: room)
        case .declineRequest(let user):
            declineRequest(of: user, in: room)
        case .revokeInvite(let token):
            askToCancelInvitation(token, in: room, of: session)
        case .editName, .editTopic:
            guard let sheet = details.sheet, let settings = sheet.settings as? RoomSettingsTabController,
                settings.editSheet == nil
            else { return }
            // The settings controller owns the editors even when About is the visible tab.
            // Leave the invoking tab and its scroll position in place under the sheet.
            if command == .editTopic {
                settings.editTopic()
            } else {
                settings.editName()
            }
        case .sharedConversations:
            if let peer {
                pushSharedConversations(with: peer, in: session)
            }
        case .showUnverifiedPeople:
            showMembers(withUnverifiedDevices: (timeline.model?.trust?.state.unverifiedPeople ?? []).map(\.user))
        case .openConversation(let other):
            closeDetails()
            session.openWithLocalPage(other, origin: .keyboard)
        case .showMore:
            details.shared?.model.loadMore()
        case .tryAgain:
            details.shared?.model.retry()
        case .browseConversations:
            closeDetails()
            presentSpaceExplorer(of: room)
        case .addConversations:
            pushAddConversations(to: room, in: session)
        case .addConversation(let child):
            addConversation(child, to: room, in: session)
        case .openLink(let text):
            open(DestinationParser.resolve(text, in: session.surface.key), on: details.sheetWindow)
        case .goToEarlierConversation:
            goToEarlierConversation(from: room, mayJoin: false, in: session)
        case .joinEarlierConversation:
            goToEarlierConversation(from: room, mayJoin: true, in: session)
        case .removeFromList, .serverAdministration:
            // No plan of the details offers these rows yet (3.13.16, 3.13.17's Remove from List…).
            Log.ui.notice("a details control no row offers was chosen")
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
        let ui = session.ui
        tasks.spawn { [weak self, weak session] in
            if case .failed(let failure) = await alerts.apply(.rule(.room(room, setting))) {
                PressRecording.refused(.notificationLevel, failure, inform: { ui.inform($0, on: self?.details.sheetWindow ?? self?.window) })
                // The pop-up moved to the level chosen; it goes back to the one the room is at.
                if let session {
                    self?.redrawDetails(in: session)
                }
            }
        }
    }

    /// Turns a switch of `room` (3.13.2; View › Show Joins and Leaves turns the second): Send Read Receipts off sends private receipts and no typing notifications from
    /// then on, and stops a typing notification under way; Show Joins and Leaves off hides the room's joins, leaves and
    /// profile changes at once. Both are settings of this Mac, kept per conversation; the details show the new value.
    func turn(_ toggle: DetailsToggle, to isOn: Bool, of room: RoomId, in session: AccountSession) {
        let key = session.surface.key
        switch toggle {
        case .readReceipts:
            parts.conversations.set(.readReceipts, of: room, account: key, to: isOn)
            if !isOn {
                session.composing.release(room)
            }
        case .showJoinsAndLeaves:
            chooseJoinsAndLeaves(shown: isOn, of: room, in: session)
        }
        redrawDetails(in: session)
    }

    /// Sets `room`'s own choice for people joining and leaving: Always Show when `shown`, else Always Hide (DESIGN
    /// 3.8.8.5), as its Activity sheet would. The conversation follows at once (the pending edit is read), and a refusal
    /// leaves it as it was. View › Show Joins and Leaves and the old switch's command both come here.
    func chooseJoinsAndLeaves(shown: Bool, of room: RoomId, in session: AccountSession) {
        let backend = session.surface.activityLines
        let capabilities = session.capabilities.current
        session.ui.spawn { _ in
            if case .queued(let change) = await backend.set([.joinsAndLeaves: shown ? .alwaysShow : .alwaysHide], in: room, capabilities: capabilities) {
                _ = await backend.follow(change)
            }
        }
    }

    /// The Address row's Copy Link: the conversation's link by its canonical alias (`Permalink.room`), as Copy Link to
    /// Conversation copies it.
    private func copyLink(of room: RoomId) {
        guard let alias = details.facts?.alias.flatMap({ try? RoomAlias($0) }) else {
            return
        }
        copy(Permalink.room(room, canonicalAlias: alias, via: []))
    }

    /// Puts `text` on the window's pasteboard.
    private func copy(_ text: String) {
        pane.pasteboard.clearContents()
        pane.pasteboard.setString(text, forType: .string)
    }

    /// Pushes `page` in the open sheet, or over the open profile panel.
    private func push(_ page: DetailsPage) {
        if let sheet = details.sheet {
            sheet.push(page)
        } else {
            details.panel?.push(page)
        }
    }

    /// The side insets of a page pushed in the open details: the sheet's or the panel's.
    private var pageInset: CGFloat {
        details.sheet != nil ? DetailsMetrics.sideInset : DetailsMetrics.panelInset
    }

    /// The Encryption row of an encrypted conversation (3.13.15): the Encryption page, which follows the facts while it
    /// is shown.
    private func pushEncryptionPage(of room: RoomId, in session: AccountSession) {
        guard let facts = details.facts else {
            return
        }
        let page = DetailsPage.cards(
            title: L10n.detailsEncryptionPage(),
            cards: DetailsPlan.encryptionCards(facts: facts, account: session.capabilities.current, unverifiedPeople: unverifiedPeopleCount), inset: pageInset
        ) { [weak self] command in
            self?.handleDetails(command, room: room)
        }
        details.encryptionPage = page.cards
        push(page)
    }

    /// "Send message keys to:" chose `sharing` for `room`, or Use Default (nil): records `setSharingPolicy` for the
    /// conversation (EI 1.18), which applies to the messages sent from then on; the page moves on the echo.
    private func chooseKeySharing(_ sharing: DetailsKeySharing?, of room: RoomId, in session: AccountSession) {
        guard details.facts?.keySharing.room != sharing else {
            return
        }
        let change: SharingPolicyChange = sharing.map { .roomOverride(room, DetailsKeySharingState.policy($0)) } ?? .clearRoomOverride(room)
        let commands = session.surface.commands
        let ui = session.ui
        tasks.spawn { [weak self, weak session] in
            do {
                _ = try await commands.submit(try Command(SharingPolicyCommand(change), lane: .independent, origin: .ui))
            } catch {
                PressRecording.refused(.keySharing, error, inform: { ui.inform($0, on: self?.details.sheetWindow ?? self?.window) })
                // The pop-up moved to the choice; it goes back to the one recorded.
                if let session {
                    self?.redrawDetails(in: session)
                }
            }
        }
    }

    /// Forget Conversation… on a conversation the account is no longer in (3.13.17, and the Conversation menu's item): asks once about `name`, the name the
    /// details showed it by (named before they close, whose facts go with them), then forgets it through
    /// `RoomActions.forget`, its switches leaving this Mac once the user confirmed; once the server agreed the
    /// conversation leaves the window.
    func confirmForget(_ room: RoomId, named name: String, in session: AccountSession) {
        let question = Confirmation(message: L10n.detailsForgetQuestion(name: name), detail: L10n.detailsForgetDetail(), confirmTitle: L10n.detailsForgetConfirm())
        session.ui.confirm(question, on: window) { [weak self, weak session] answer in
            guard case .confirmed = answer, let session else {
                return
            }
            // The user forgot the conversation: its switches leave this Mac now. A forget the server refuses leaves the
            // conversation held with the account's settings, which is said with the refusal.
            self?.parts.conversations.forget(room, account: session.surface.key)
            let actions = session.actions
            session.ui.spawn { [weak self, weak session] ui in
                let end: CommandEnd
                do {
                    end = try await actions.forget(room)
                } catch {
                    Log.ui.error("a forget could not be recorded: \(cases: error)")
                    ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
                    return
                }
                switch end {
                case .accepted:
                    if let session, session.shownRoom == room {
                        session.showNoRoom()
                    }
                case .failed(let failure):
                    ui.inform(RoomAdminCopy.failure(failure), on: self?.window)
                case .withdrawn, .stoppedWaiting:
                    break
                }
            }
        }
    }

    /// Pushes `user`'s person page inside the sheet (3.13.3); its Message, Verify, Shared Conversations and menu act on
    /// `user`. It follows the presence reports while it is pushed, as the profile panel does, and shows the person's local
    /// time once their shared time zone is read.
    func pushPersonPage(of user: UserId, in session: AccountSession) {
        guard let sheet = details.sheet, let room = details.room else {
            return
        }
        let member = details.feed?.shown?.groups.flatMap(\.members).first { $0.id == user }
        let photo = member?.photo.flatMap { details.images[DetailsPhotoKey(uri: $0, size: .full)] }
        let name = member?.name ?? user.rawValue
        let presence = Self.profilePresence(of: user, in: session)
        prepareSharedConversations(with: user, in: session)
        let profile = DetailsPlan.personPage(
            of: user, name: name, own: session.surface.account.userId, account: session.capabilities.current, photo: photo,
            offersMessage: offersProfileMessage(to: user, in: session), presence: presence.line, status: presence.status,
            localTime: localTime(of: user), trust: trust(of: user))
        let page = DetailsPage.person(profile) { [weak self] command in self?.handleDetails(command, room: room, person: user) }
        page.profile?.overflowMenu = { [weak self] in
            self?.personMenu(of: user, in: room)
        }
        details.personPage = page.profile
        sheet.push(page)
        readTimeZone(of: user, in: session)
        readMembership(of: user, in: room, session: session)
        readGuestMessageAvailability(for: [user], in: session)
        if let uri = member?.photo {
            requestProfilePhoto(uri, in: session)
        }
        watchPerson(user, in: room, session: session) { [weak self, weak session] stored, profile in
            guard let self, let session else {
                return
            }
            self.pushedPersonChanged(stored, profile, of: user, in: session)
        }
    }

    /// The ⋯ menu of a person's profile (3.13.3): Copy User ID, then Block or Unblock and Report…, each under its gate.
    func personMenu(of user: UserId, in room: RoomId?) -> NSMenu? {
        guard let session, details.room == room else {
            return nil
        }
        let account = session.capabilities.current
        let name = personName(of: user)
        let menu = NSMenu()
        menu.addItem(DetailsMenuItem(title: L10n.detailsCopyUserID()) { [weak self] in self?.copy(user.rawValue) })
        var items: [NSMenuItem] = []
        if account.availability(of: .ignoreUser) == .offered, user != session.surface.account.userId {
            if details.facts?.ignored.contains(user) == true {
                items.append(DetailsMenuItem(title: L10n.detailsUnblockPerson(name: UserText(name))) { [weak self] in self?.unblock(user) })
            } else {
                items.append(DetailsMenuItem(title: L10n.detailsBlockPerson(name: UserText(name))) { [weak self] in self?.confirmBlock(user, name: name) })
            }
        }
        if DetailsPlan.reportsUsers(account) {
            items.append(DetailsMenuItem(title: L10n.detailsReportPerson()) { [weak self] in self?.presentReport(.user(user)) })
        }
        if let administration = serverAdministrationItem(of: user, name: name, session: session) {
            items.append(administration)
        }
        if !items.isEmpty {
            menu.addItem(.separator())
            items.forEach(menu.addItem)
        }
        if let room {
            let moderation = moderationItems(of: user, name: name, in: room, session: session)
            if !moderation.isEmpty {
                menu.addItem(.separator())
                moderation.forEach(menu.addItem)
            }
        }
        return menu
    }

    /// The member menu of the Members tab (3.13.5, `channel-management/026`), on a member's ⋯ and a right-click on the
    /// member: for another person Message and Verify… as their person page offers them, and Mention while this
    /// conversation's message box is shown and the user may post in it; then the person page's ⋯ menu (Copy User ID,
    /// Block… or Unblock and Report… under their gates, Remove (Cancel Invitation… for an invited person) and Ban where the
    /// room's rules let the account do them to this person now), with Role › after Copy User ID where the room's power
    /// levels let the user change this person's level; the user's own row offers what that menu offers on their own
    /// page. Each item does what the matching control elsewhere does; building the menu reads only what the open details
    /// hold and sends nothing. The member's displayed group supplies their membership, so Remove,
    /// Cancel Invitation and Ban are judged on it.
    func memberMenu(of user: UserId, in room: RoomId) -> NSMenu? {
        guard let session, details.room == room else {
            return nil
        }
        guard let menu = personMenu(of: user, in: room) else {
            return nil
        }
        guard user != session.surface.account.userId else {
            return menu
        }
        var leading: [NSMenuItem] = []
        if offersProfileMessage(to: user, in: session) {
            leading.append(DetailsMenuItem(title: L10n.detailsMessage()) { [weak self] in self?.handleDetails(.message, room: room, person: user) })
        }
        if !trust(of: user).isVerified, session.capabilities.current.availability(of: .verifyOtherDevice) == .offered {
            leading.append(
                DetailsMenuItem(title: L10n.detailsVerifyPerson(name: UserText(personName(of: user)))) { [weak self] in
                    self?.handleDetails(.verify, room: room, person: user)
                })
        }
        if mayMention(in: room, session: session) {
            leading.append(DetailsMenuItem(title: L10n.detailsMentionPerson()) { [weak self] in self?.mention(user, in: room) })
        }
        for (index, item) in leading.enumerated() {
            menu.insertItem(item, at: index)
        }
        if let role = roleItem(of: user, in: room), let copy = menu.items.firstIndex(where: { $0.title == L10n.detailsCopyUserID() }) {
            menu.insertItem(.separator(), at: copy + 1)
            menu.insertItem(role, at: copy + 2)
        }
        return menu
    }

    /// Whether Mention can put a mention in `room`'s message box: the box is the shown conversation's, shown in place of
    /// a bar, and the room's rules let the user post a message there.
    private func mayMention(in room: RoomId, session: AccountSession) -> Bool {
        guard session.shownRoom == room, let composer = pane.composer, composer.model.room == room, case .composer = pane.standing,
            let type = try? FabricSync.ComposerContent.messageType()
        else {
            return false
        }
        return details.facts?.capabilities.send(type) == .allowed
    }

    /// Mention: closes the details and puts `user`'s mention, by the name the list shows, at the caret of `room`'s message
    /// box, which takes the keyboard; nothing is sent. The one act that puts a person's mention in the box from outside it.
    func mention(_ user: UserId, in room: RoomId) {
        guard let session, mayMention(in: room, session: session), let composer = pane.composer else {
            return
        }
        let name = personName(of: user)
        closeDetails()
        let text = composer.textView
        window?.makeFirstResponder(text)
        text.insertPill(.user(user), displayText: name, replacing: text.selectedRange())
    }

    /// Role › for `user` in `room` (3.13.5): the roles Room Settings' Roles card offers (Admin, Moderator, Member at the
    /// room's default), each present only where the room's power levels let the user give it to this person, with a
    /// checkmark on the current one and, for a level that is none of them, a checked "Custom (level n)" first that changes
    /// nothing. None for the user's own row (lowering one's own role is Settings' question), for a person at or above the
    /// user's power, for a version 12 creator, or while the power levels are not read. Choosing a role sets the level
    /// through the act the Roles card uses (`setRole`); the user's own level is asked about first, as the card asks
    /// (`confirmLevelChange`), since the user could not take it back.
    private func roleItem(of user: UserId, in room: RoomId) -> NSMenuItem? {
        guard let session, user != session.surface.account.userId, let capabilities = details.facts?.capabilities,
            case .known(let power) = capabilities.powerReading, case .upTo(let ceiling) = capabilities.assignableLevels(for: user),
            case .level(let current) = power.power(of: user)
        else {
            return nil
        }
        let levels = power.levels
        let own = power.power(of: session.surface.account.userId)
        var seen: Set<Int64> = []
        let choices = RoomAdminWords.roleChoices(levels: levels).filter { EffectivePower.level($0.level) <= ceiling && seen.insert($0.level).inserted }
        guard choices.contains(where: { $0.level != current }) else {
            return nil
        }
        let roles = NSMenu()
        if !choices.contains(where: { $0.level == current }) {
            let custom = NSMenuItem(title: RoomAdminWords.role(current, levels: levels), action: nil, keyEquivalent: "")
            custom.state = .on
            roles.addItem(custom)
        }
        for choice in choices {
            let item = DetailsMenuItem(title: choice.title) { [weak self, weak session] in
                guard choice.level != current, let self, let session, self.session === session else {
                    return
                }
                self.confirmLevelChange(of: user, to: choice, own: own, in: session, on: self.details.sheetWindow ?? self.window) { [weak self] in
                    self?.setRole(of: user, to: choice.level, in: room)
                }
            }
            item.state = choice.level == current ? .on : .off
            roles.addItem(item)
        }
        let item = NSMenuItem(title: L10n.detailsRoleMenu(), action: nil, keyEquivalent: "")
        item.submenu = roles
        return item
    }

    /// A person's name as the open details show it: the member row's, the panel's, else the user ID.
    func personName(of user: UserId) -> String {
        if let member = details.feed?.shown?.groups.flatMap(\.members).first(where: { $0.id == user }) {
            return member.name
        }
        if let peer = details.facts?.peer, peer.user == user, let name = peer.name {
            return name
        }
        return user.rawValue
    }

    /// Block…: asks once over the open details, then adds `user` to the account's ignored users (`ignore_users.md`); the
    /// menu reads Unblock once the list comes back through sync.
    func confirmBlock(_ user: UserId, name: String) {
        guard let asking = session else {
            return
        }
        let question = Confirmation(
            message: L10n.detailsBlockQuestion(name: UserText(name)), detail: L10n.detailsBlockDetail(), confirmTitle: L10n.detailsBlockConfirm(),
            destructive: true, defaultButton: .cancel, identifying: user)
        asking.ui.confirm(question, on: details.sheetWindow ?? window) { [weak self, weak asking] answer in
            guard case .confirmed = answer, let session = asking, self?.session === session else {
                return
            }
            let ignored = session.surface.ignoredUsers
            let capabilities = session.capabilities.current
            let ui = session.ui
            self?.tasks.spawn { [weak self] in
                let outcome = await ignored.ignore(user, capabilities: capabilities)
                if outcome != .recorded {
                    Log.ui.notice("a block was not recorded: \(cases: outcome)")
                    PressRecording.refused(.block, inform: { ui.inform($0, on: self?.details.sheetWindow ?? self?.window) })
                }
            }
        }
    }

    /// Unblock: removes `user` from the account's ignored users.
    func unblock(_ user: UserId) {
        guard let session else {
            return
        }
        let ignored = session.surface.ignoredUsers
        let capabilities = session.capabilities.current
        let ui = session.ui
        tasks.spawn { [weak self] in
            let outcome = await ignored.unignore(user, capabilities: capabilities)
            if outcome != .recorded {
                Log.ui.notice("an unblock was not recorded: \(cases: outcome)")
                PressRecording.refused(.unblock, inform: { ui.inform($0, on: self?.details.sheetWindow ?? self?.window) })
            }
        }
    }

    /// Starts the list as the profile opens, so its disclosure can count local and server rooms before it is pressed.
    func prepareSharedConversations(with person: UserId, in session: AccountSession) {
        guard person != session.surface.account.userId, session.capabilities.current.availability(of: .mutualRooms) != .needsFullAccount else {
            details.shared = nil
            return
        }
        if details.shared?.model.user == person { return }
        details.shared = SharedConversationsFeed(
            model: session.makeMutualRooms(with: person), own: session.surface.account.userId, readers: session.surface.readers,
            previews: DirectoryReaderPreviews(reader: session.surface.links.directory), photos: session.avatars,
            photoPixels: Int((DetailsMetrics.conversationAvatar * (window?.backingScaleFactor ?? 2)).rounded(.up)),
            locale: parts.locale, clock: parts.time.continuous, options: { [weak self] in self?.parts.displayOptions.options ?? .standard }
        ) { [weak self, weak session] in
            guard let self, let session, self.details.owner === session, self.details.shared?.model.user == person else { return }
            let count = self.sharedConversationsCount(for: person)
            if let page = self.details.personPage, page.content.userID == person.rawValue {
                page.showSharedConversationsCount(count)
            } else if let panel = self.details.panel, panel.content.userID == person.rawValue {
                panel.showSharedConversationsCount(count)
            }
        }
    }

    /// The count of the same list the disclosure opens, in the application's locale.
    func sharedConversationsCount(for person: UserId) -> String? {
        guard let shared = details.shared, shared.model.user == person, let count = shared.count else { return nil }
        return count.formatted(.number.locale(parts.locale))
    }

    /// Shared Conversations of `person` uses the profile's running list and opens each result from either profile host.
    func pushSharedConversations(with person: UserId, in session: AccountSession) {
        prepareSharedConversations(with: person, in: session)
        guard let shared = details.shared else { return }
        let page = DetailsPage.cards(title: L10n.detailsSharedConversations(), cards: [], inset: pageInset) { [weak self, weak session, weak shared] command in
            guard let self, let session, let shared, self.session === session, self.details.shared === shared else { return }
            switch command {
            case .openConversation(let room):
                self.closeDetails()
                session.openWithLocalPage(room, origin: .keyboard)
            case .showMore:
                shared.model.loadMore()
            case .tryAgain:
                shared.model.retry()
            default:
                break
            }
        }
        guard let cards = page.cards else {
            return
        }
        shared.attach(cards)
        push(page)
    }

    /// Add Conversations… of a space (3.13.2): a page of the account's conversations not in the space yet, read from the
    /// store whatever the list shows; a row places its conversation in the space. The read shows only on the page that
    /// asked for it (the once-and-order audit's T-13): a page left and opened again reads again, and the first read,
    /// landing late, would list again a conversation already placed from the newer page. A store that cannot be read
    /// says so on the page (Y-40), never that every conversation is already in the space.
    private func pushAddConversations(to space: RoomId, in session: AccountSession) {
        guard let sheet = details.sheet else {
            return
        }
        let page = DetailsPage.cards(title: L10n.detailsAddConversationsPage(), cards: []) { [weak self] command in
            self?.handleDetails(command, room: space)
        }
        details.addPage = page.cards
        sheet.push(page)
        let readers = session.surface.readers
        let locale = parts.locale
        tasks.spawn { [weak self, weak cards = page.cards] in
            let entries = await Self.addableConversations(to: space, readers: readers, locale: locale)
            await self?.details.addableRead?()
            guard let self, let cards, self.details.room == space, self.details.addPage === cards else {
                return
            }
            self.details.addable = entries ?? []
            cards.show(DetailsPlan.addConversationsCards(entries))
        }
    }

    /// Places `child` in `space` (`SpacePlacement`); once queued, its row leaves the page; a refusal says why.
    private func addConversation(_ child: RoomId, to space: RoomId, in session: AccountSession) {
        let placement = session.surface.admin.spacePlacement
        session.ui.spawn { [weak self] ui in
            let outcome = await placement.place(child, in: space)
            guard let self else {
                return
            }
            switch outcome {
            case .queued:
                guard self.details.room == space else {
                    return
                }
                self.details.addable.removeAll { $0.room == child }
                self.details.addPage?.show(DetailsPlan.addConversationsCards(self.details.addable))
            case .refused(let refusal):
                ui.inform(RoomCopy.placement(refusal), on: self.details.sheetWindow ?? self.window)
            case .failed(let failure):
                ui.inform(RoomAdminCopy.failure(failure), on: self.details.sheetWindow ?? self.window)
            }
        }
    }

    /// The conversations Add Conversations… offers for `space`: every joined conversation that is not a space and not one
    /// of the space's children yet, by name; nil when the store cannot be read.
    nonisolated static func addableConversations(to space: RoomId, readers: ReaderPool, locale: Locale) async -> [DetailsConversationEntry]? {
        do {
            let named = try await readers.read { snapshot throws(StoreFailure) -> [(RoomId, RoomDisplayName?)] in
                let children = Set(try SpaceChildren.ordered(of: space, in: snapshot))
                var found: [(RoomId, RoomDisplayName?)] = []
                for room in try ConversationMenuReads.joinedRooms(in: snapshot) where room != space && !children.contains(room) {
                    switch try RoomSummaryRead.summary(of: room, in: snapshot) {
                    case .summarised(let summary) where summary.kind == .space: continue
                    case .summarised(let summary): found.append((room, summary.displayName))
                    case .notSummarised: found.append((room, nil))
                    }
                }
                return found
            }.value
            return named.map { room, name in
                DetailsConversationEntry(room: room, name: name.map { RoomListText.title(RoomTitle($0, locale: locale), locale: locale) } ?? L10n.roomTitleUnnamed())
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } catch {
            Log.ui.error("a space's addable conversations could not be read: \(cases: error)")
            return nil
        }
    }
}

/// Feeds the profile's count and section from the same shared rooms query, keeping the pushed page's reading order.
@MainActor
final class SharedConversationsFeed {
    /// Follows the list.
    private var follower: MutualRoomsFollower?
    /// The profile and page read the same list.
    let model: MutualRoomsModel
    /// Redraws the disclosure when its count changes.
    private let countChanged: @MainActor () -> Void
    /// The page, while pushed.
    private weak var page: DetailsCardsPageView?
    /// The account's store, which names the rows.
    private let readers: ReaderPool
    private let own: UserId
    /// Reads a server-side room summary using the same reader as room previews.
    private let previews: DirectoryReaderPreviews
    /// Decodes compact room pictures as they come in.
    private let photos: any RoomAvatarImages
    /// Pixel size of the 20 pt room pictures on this window's display.
    private let photoPixels: Int
    /// The window's current motion setting.
    private let options: @MainActor () -> DisplayOptions
    /// The locale names are formatted in.
    private let locale: Locale
    /// The reads.
    private let tasks = ModelTasks()
    /// The clock for the delayed skeleton.
    private let clock: any Clock<Duration>
    /// The pending skeleton delay.
    private let loadingWait = ModelTasks()
    /// Whether a local or server page is still being read.
    private var loading = false
    /// Summaries read locally or from the directory reader.
    private var summaries: [RoomId: SharedConversationSummary] = [:]
    /// Room IDs already sent through the summary reader, and the ones whose read could not supply a name.
    private var requested: Set<RoomId> = []
    /// Lookup failures use a static row with no open action.
    private var unavailable: Set<RoomId> = []
    /// The room's picture followers and decoded images.
    private var pictures: [RoomId: PersonPicture] = [:]
    /// The pixels are cached while the profile is open.
    private var images: [RoomId: CGImage] = [:]
    /// The list last handed on.
    private var list: MutualRoomsList?
    /// The merged disclosure count, once the local list has been read.
    var count: Int64? { list?.count }
    /// The order of room targets on the currently open page.
    private var order: [RoomId] = []

    /// Starts the first read for the profile. A pushed page can bind to this result later.
    init(
        model: MutualRoomsModel, own: UserId, readers: ReaderPool, previews: DirectoryReaderPreviews, photos: any RoomAvatarImages, photoPixels: Int,
        locale: Locale, clock: any Clock<Duration>, options: @escaping @MainActor () -> DisplayOptions, countChanged: @escaping @MainActor () -> Void
    ) {
        self.model = model
        self.own = own
        self.readers = readers
        self.previews = previews
        self.photos = photos
        self.photoPixels = photoPixels
        self.locale = locale
        self.clock = clock
        self.options = options
        self.countChanged = countChanged
        follower = MutualRoomsFollower(model: model) { [weak self] list in
            self?.changed(list)
        }
        showLoading(true)
        model.load()
    }

    /// Orders an opening from the model's groups, then keeps the displayed order for subsequent pages.
    func attach(_ page: DetailsCardsPageView) {
        self.page = page
        order = list?.grouped.map(\.room) ?? []
        if let list { show(list) }
        if loading, skeletonReady { page.showLoadingRow(true) }
    }

    /// The list changed. The page can draw known rooms without waiting for the others' summaries.
    private func changed(_ list: MutualRoomsList) {
        let oldCount = count
        self.list = list
        if count != oldCount { countChanged() }
        if case .loading = list.server {
            showLoading(true)
        } else {
            showLoading(false)
        }
        show(list)
    }

    /// Reads new summaries in one store snapshot and asks the directory reader only for rooms still unknown.
    private func resolve(_ rooms: [RoomId]) {
        let readers = readers
        let locale = locale
        let own = own
        tasks.spawn { [weak self] in
            let local = await Self.localSummaries(of: rooms, own: own, readers: readers, locale: locale)
            guard let self else {
                return
            }
            for room in rooms {
                if let summary = local[room] {
                    self.resolved(summary, for: room)
                } else {
                    self.resolveRemotely(room)
                }
            }
            if let list = self.list {
                self.show(list)
            }
        }
    }

    /// Resolves a server-only room's summary without opening or peeking at its transcript.
    private func resolveRemotely(_ room: RoomId) {
        let previews = previews
        tasks.spawn { [weak self] in
            let result = try? await previews.summary(of: .room(room), via: [])
            guard let self else { return }
            let name = result?.name.map { RoomListText.title(.plain($0), locale: self.locale) }
            if let result, let name, !name.isEmpty {
                self.resolved(SharedConversationSummary(name: name, avatar: result.avatar), for: room)
            } else if let result, let alias = result.alias {
                self.resolved(SharedConversationSummary(name: alias.rawValue, avatar: result.avatar), for: room)
            } else {
                self.unavailable.insert(room)
            }
            if let list = self.list { self.show(list) }
        }
    }

    /// Keeps the name and starts its thumbnail without delaying the compact row.
    private func resolved(_ summary: SharedConversationSummary, for room: RoomId) {
        summaries[room] = summary
        guard let uri = summary.avatar else { return }
        let picture = PersonPicture()
        pictures[room] = picture
        picture.changed = { [weak self] state in
            guard let self, let pixels = state.pixels, self.images[room] !== pixels else { return }
            self.images[room] = pixels
            if let list = self.list { self.show(list) }
        }
        picture.observe(uri, pixels: photoPixels, from: photos)
    }

    /// Shows `list` as the page's cards.
    private func show(_ list: MutualRoomsList) {
        guard let page else { return }
        let current = Set(list.rooms.map(\.room))
        order = order.filter(current.contains)
        let kept = Set(order)
        order += list.rooms.map(\.room).filter { !kept.contains($0) }
        let rows = order.map { room in
            if let summary = summaries[room] {
                let photo = images[room].map(AvatarContent.photo)
                let lead: DetailsConversationRow.Lead?
                if let peer = summary.peer {
                    lead = .person(photo ?? .defaultAvatar(userID: peer))
                } else if let glyph = summary.glyph {
                    lead = .room(glyph)
                } else {
                    lead = photo.map(DetailsConversationRow.Lead.picture)
                }
                return DetailsConversationEntry(room: room, name: summary.name, lead: lead)
            }
            if unavailable.contains(room) {
                return DetailsConversationEntry(room: room, name: L10n.detailsSharedRoomUnavailable(), style: .unavailable)
            }
            return DetailsConversationEntry(room: room, name: "", style: .pending)
        }
        page.showConversationCards(DetailsPlan.sharedCards(rows, server: list.server, caption: list.caption), options: options())
        let missing = order.filter { requested.insert($0).inserted }
        if !missing.isEmpty { resolve(missing) }
    }

    /// Whether the current page delay has elapsed before its view was installed.
    private var skeletonReady = false

    /// The skeleton belongs after the rows, and only appears if the current wait lasts 150 ms.
    private func showLoading(_ loading: Bool) {
        guard self.loading != loading else {
            return
        }
        self.loading = loading
        skeletonReady = false
        loadingWait.cancelAll()
        guard loading else {
            page?.showLoadingRow(false)
            return
        }
        let clock = clock
        loadingWait.spawn { [weak self] in
            guard (try? await clock.sleep(for: .seconds(MotionToken.loadingDelay.seconds))) != nil else {
                return
            }
            self?.skeletonReady = true
            self?.page?.showLoadingRow(true)
        }
    }

    /// The store's summaries with a real display title. Missing summaries still need the room summary reader.
    nonisolated private static func localSummaries(
        of rooms: [RoomId], own: UserId, readers: ReaderPool, locale: Locale
    ) async -> [RoomId: SharedConversationSummary] {
        await StoreReadRetry.once {
            try await readers.read { snapshot throws(StoreFailure) -> [RoomId: SharedConversationSummary] in
                var named: [RoomId: SharedConversationSummary] = [:]
                for room in rooms {
                    guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else { continue }
                    if case .roomId = summary.displayName { continue }
                    let title = RoomListText.title(RoomTitle(summary.displayName, locale: locale), locale: locale)
                    let face = try ConversationFaces.face(of: room, own: own, summary: summary, in: snapshot)
                    var item = SharedConversationSummary(name: title, avatar: summary.avatar, peer: face.person)
                    if face == .room, summary.kind == .room, summary.avatar == nil {
                        let rule = try RoomFacts(account: own).joinRule(of: room, in: snapshot)
                        if rule != .notKnown { item.glyph = RoomAccessGlyph(joinRule: rule) == .open ? .number : .lock }
                    }
                    named[room] = item
                }
                return named
            }.value
        } ?? [:]
    }
}

/// A compact shared room's title and photo URI.
private nonisolated struct SharedConversationSummary: Sendable {
    /// The resolved room name or alias.
    let name: String
    /// The room's thumbnail, when one was advertised.
    let avatar: MxcUri?
    var peer: UserId?
    var glyph: DetailsValueGlyph?
}

/// A menu item that runs a closure: the items of the details' person menus and the space tile's menu.
nonisolated final class DetailsMenuItem: NSMenuItem {
    /// What choosing the item does.
    private let run: @MainActor () -> Void

    /// An item titled `title` running `run`.
    init(title: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(chosen(_:)), keyEquivalent: "")
        target = self
    }

    /// Items are built in code only.
    required init(coder: NSCoder) {
        run = {}
        super.init(coder: coder)
    }

    /// The item was chosen.
    @MainActor @objc private func chosen(_ sender: Any?) {
        run()
    }
}
