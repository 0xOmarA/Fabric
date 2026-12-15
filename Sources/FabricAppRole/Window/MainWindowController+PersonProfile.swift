package import AppKit
internal import FabricAPI
package import FabricAccount
package import FabricCore
internal import FabricComponents
internal import FabricPresentation
internal import FabricProtocol
internal import FabricRuntime
internal import FabricSearch
internal import FabricStore
internal import FabricStrings
internal import FabricSync
package import FabricUI

/// A person reached outside a conversation's own details (DESIGN.md 3.13.3): a click on a person (a user pill, a
/// sender) opens the profile card there, in Slack's own popover card (`CardPopover`), and a user link or the card's View Profile opens the person page in the
/// profile panel, the right card slot the thread card uses, beside the shown conversation.
extension MainWindowController {
    /// The originating card already names the person and may have a picture. Open with that information
    /// in this click, then let the usual profile read and higher-resolution subscription refresh the panel.
    func openDirectoryProfile(_ person: SearchPerson, in session: AccountSession) {
        details.personOpening &+= 1
        let image = person.photo.flatMap { session.profilePhotos.keptPhoto($0) }
        openPersonPanelNow(
            of: person.user, in: session, namedIn: nil,
            prefetched: PrefetchedPerson(name: person.name, photo: person.photo, image: image))
    }

    /// The person page of `user` in the profile panel, beside the shown conversation (if any), which the panel belongs
    /// to and closes with: it opens at once under the user's ID, names and pictures the person from the one profile
    /// lookup once it answers, with the local time of the time zone that lookup shares, shows the presence and status
    /// message the runtime holds (following them while it is open), and offers Message, Verify, Shared Conversations and the ⋯ menu each under its gate. The panel is one of the
    /// account's: its scope closes it when the account leaves, and its lookup shows nothing after that.
    ///
    /// Opened from a conversation (`conversation`: the card's View Profile, a user link in a message), the person keeps
    /// the name and picture that conversation shows, their member event's, the room's own when they set one there: inside
    /// a conversation a person looks the same everywhere (the lead's decision of 2026-11-18). Opened outside any, the
    /// profile's.
    func openPersonPanel(of user: UserId, in session: AccountSession, namedIn conversation: RoomId? = nil) {
        details.personOpening &+= 1
        let opening = details.personOpening
        let openedFromShownConversation = conversation != nil && session.shownRoom == conversation
        let open = { [weak self, weak session] (prefetched: PrefetchedPerson?) in
            guard let self, let session, self.details.personOpening == opening, self.session === session,
                !openedFromShownConversation || session.shownRoom == conversation
            else {
                return
            }
            // The first of the read and the bound opens the page; the other finds it opened and does nothing.
            self.details.personOpening &+= 1
            self.openPersonPanelNow(of: user, in: session, namedIn: conversation, prefetched: prefetched)
        }
        let clock = OpenedClock.continuous(of: parts.time)
        tasks.spawn {
            do throws(CancellationError) {
                try await clock.sleep(for: Self.personPagePhotoWait)
            } catch {
                return
            }
            open(nil)
        }
        let readers = session.surface.readers
        let photos = session.profilePhotos
        let pixels = Int((DetailsMetrics.photoMaximum * (window?.backingScaleFactor ?? 2)).rounded(.up))
        session.ui.spawn { [weak session] _ in
            guard let session else {
                return
            }
            var stored: StoredMemberProfile?
            if let conversation {
                stored = try? await readers.read { snapshot throws(StoreFailure) in
                    try StoredMemberNames.shown(of: user, in: conversation, snapshot: snapshot)
                }.value
            }
            // The message already has the room's identity. A server profile can supply the
            // person's time zone later, but it cannot override the room's name or photo.
            let name: String
            let photo: MxcUri?
            if let member = Self.memberIdentity(of: user, stored: stored) {
                (name, photo) = member
            } else {
                let profile = await session.personProfile(of: user)
                (name, photo) = Self.panelNaming(of: user, stored: nil, server: profile, keeping: nil)
            }
            guard let photo else {
                open(PrefetchedPerson(name: name, photo: nil, image: nil))
                return
            }
            if let image = photos.keptPhoto(photo) {
                open(PrefetchedPerson(name: name, photo: photo, image: image))
                return
            }
            let arrival = PhotoArrival()
            let picture = PersonPicture()
            picture.changed = { state in arrival.image = arrival.image ?? state.pixels }
            picture.observe(photo, pixels: pixels, from: photos)
            for _ in 0..<Self.personPagePhotoSteps where arrival.image == nil {
                do throws(CancellationError) {
                    try await clock.sleep(for: Self.personPagePhotoWait / Self.personPagePhotoSteps)
                } catch {
                    break
                }
            }
            picture.cancel()
            open(PrefetchedPerson(name: name, photo: photo, image: arrival.image))
        }
    }

    /// The most the person page waits before it opens for its person's name and photo: the loading wait (C38, 150 ms).
    /// A page whose person is read and whose photo is decoded within it opens with both; after it, the page opens with
    /// the user ID and the default avatar and takes them as they come.
    static let personPagePhotoWait = Duration.milliseconds(150)
    /// The steps the wait for the decoded photo looks in: every 10 ms.
    static let personPagePhotoSteps = 15

    /// Opens the person page of `user` now, with `prefetched`, their name and photo read before it opened, when there is
    /// one (`openPersonPanel`).
    private func openPersonPanelNow(of user: UserId, in session: AccountSession, namedIn conversation: RoomId?, prefetched: PrefetchedPerson?) {
        closeProfileCard()
        let replacingPanel = details.panel != nil
        closeDetails(keepingPanelSpace: replacingPanel)
        let slot = PresentationSlot()
        slot.presentation = session.ui.own(.profilePanel) { [weak self] in
            guard let self, let shown = slot.presentation, self.details.presentation === shown else {
                return
            }
            self.closeDetails()
        }
        guard let presentation = slot.presentation else {
            if replacingPanel { timeline.changingPane { split.showRightCard(false) } }
            return
        }
        let room = session.shownRoom
        let me = session.surface.account.userId
        details.room = room
        details.account = session.surface.key
        details.owner = session
        details.presentation = presentation
        let firstName = prefetched?.name ?? user.rawValue
        details.panelPerson = PanelPerson(user: user, name: firstName, photo: prefetched?.photo)
        if let photo = prefetched?.photo, let image = prefetched?.image {
            details.images[DetailsPhotoKey(uri: photo, size: .full)] = image
        }
        peopleTrust?.follow(user)
        prepareSharedConversations(with: user, in: session)
        let panel = ProfilePanelController(
            content: personPanelContent(of: user, name: firstName, in: session), embedsHeader: false
        ) {
            [weak self, weak session] command in
            guard let self, let session else {
                return
            }
            self.handlePersonPanel(command, of: user, in: session)
        }
        panel.body.overflowMenu = { [weak self] in
            self?.personMenu(of: user, in: room)
        }
        details.panel = panel
        releaseThreadForOtherContent()
        inspector.show(.profile(user), controller: panel)
        sideCard.slots.fill(.header, with: panel.headerController)
        timeline.changingPane { split.showRightCard(true) }
        if let photo = prefetched?.photo { requestProfilePhoto(photo, in: session) }
        followPanelPresence(of: user, in: session)
        readGuestMessageAvailability(for: [user], in: session)
        if let room {
            readMembership(of: user, in: room, session: session)
        }
        let ticket = details.ticket
        let readers = session.surface.readers
        session.ui.spawn { [weak self, weak session] _ in
            guard let session else {
                return
            }
            let profile = await session.personProfile(of: user)
            var stored: StoredMemberProfile?
            if let conversation {
                stored = try? await readers.read { snapshot throws(StoreFailure) in
                    try StoredMemberNames.shown(of: user, in: conversation, snapshot: snapshot)
                }.value
            }
            var facts: DetailsRoomFacts?
            if let room {
                facts = await Self.readDetails(of: room, for: me, readers: readers)
            }
            let (name, photo) = Self.panelNaming(
                of: user, stored: stored, server: profile, keeping: prefetched?.name, previousPhoto: prefetched?.photo)
            // A person from another server named like someone the account shares a conversation with: the page says so.
            let lookAlike = (try? await readers.read { snapshot throws(StoreFailure) in
                try PersonAsides.lookAlike(of: user, named: name, own: me, store: snapshot)
            }.value) ?? nil
            guard let self, self.details.ticket == ticket, self.details.panel === panel else {
                return
            }
            self.details.panelPerson = PanelPerson(
                user: user, name: name, photo: photo, serverUnavailable: Self.serverUnavailable(profile.lookup), lookAlike: lookAlike)
            self.details.timeZones[user] = profile.timeZone
            if let facts, let room {
                self.details.facts = facts
                self.details.watch = DetailsWatch(session: session, room: room, first: facts) { [weak self] facts in
                    self?.detailsChanged(facts, of: room)
                }
            }
            panel.show(self.personPanelContent(of: user, name: name, in: session))
            self.followLocalTime(in: session)
            if let photo {
                self.statistics.profilePhotos.append(photo)
                self.requestProfilePhoto(photo, in: session)
            }
            self.watchPerson(user, in: conversation, session: session) { [weak self, weak session] stored, profile in
                guard let self, let session else {
                    return
                }
                self.panelPersonChanged(profile, stored: conversation == nil ? nil : stored, of: user, in: session)
            }
        }
    }

    /// Follows `user` while their panel or pushed page is open (`PersonProfileWatch`): `changed` shows each new read, and
    /// the app's activations reach the watch through the session.
    func watchPerson(
        _ user: UserId, in room: RoomId?, session: AccountSession, changed: @escaping @MainActor (StoredMemberProfile, ServerProfile) -> Void
    ) {
        let watch = PersonProfileWatch(of: user, in: room, session: session, changed: changed)
        details.personWatch = watch
        session.personActivated = { [weak watch] in
            watch?.activated()
        }
    }

    /// A new read of the panel's person: their name (kept when the lookup failed), photo and time zone as their profile
    /// now holds them, or, for a panel opened from a conversation, as that conversation's member event `stored` states
    /// them; the panel is drawn again and a new photo asked for.
    func panelPersonChanged(_ profile: ServerProfile, stored: StoredMemberProfile? = nil, of user: UserId, in session: AccountSession) {
        guard details.panel != nil, let shown = details.panelPerson, shown.user == user else {
            return
        }
        let (name, photo) = Self.panelNaming(of: user, stored: stored, server: profile, keeping: shown.name, previousPhoto: shown.photo)
        details.panelPerson = PanelPerson(
            user: user, name: name, photo: photo, serverUnavailable: Self.serverUnavailable(profile.lookup, keeping: shown.serverUnavailable))
        details.timeZones[user] = profile.timeZone
        if let photo, photo != shown.photo {
            statistics.profilePhotos.append(photo)
            requestProfilePhoto(photo, in: session)
        }
        redrawDetails(in: session)
        followLocalTime(in: session)
    }

    /// Keeps a previous trouble report through cancellation; an empty successful read clears it.
    private static func serverUnavailable(_ lookup: ProfileLookup, keeping previous: Bool = false) -> Bool {
        switch lookup {
        case .failed(.connectivity), .failed(.outcomeUnknown), .failed(.serverTransient), .failed(.rateLimited), .failed(.protocolViolation): true
        case .found, .notFound, .failed: false
        case .cancelled: previous
        }
    }

    /// The name and photo the person panel shows: the member event's that `stored` states, when the panel was opened from
    /// a conversation and the store holds one (no photo there is no photo, as the conversation draws them); else the
    /// profile's, its name kept as `keeping` when the lookup failed.
    static func panelNaming(
        of user: UserId, stored: StoredMemberProfile?, server profile: ServerProfile, keeping: String?, previousPhoto: MxcUri? = nil
    ) -> (String, MxcUri?) {
        if let member = memberIdentity(of: user, stored: stored) { return member }
        switch profile.lookup {
        case .found:
            return (RoomCopy.profileName(profile.lookup) ?? user.rawValue, profile.photo)
        case .notFound:
            return (keeping ?? user.rawValue, nil)
        case .failed, .cancelled:
            return (keeping ?? user.rawValue, previousPhoto)
        }
    }

    private static func memberIdentity(of user: UserId, stored: StoredMemberProfile?) -> (String, MxcUri?)? {
        guard let stored, stored != StoredMemberProfile(name: .unnamed, photo: .noPhoto) else { return nil }
        var name = user.rawValue
        if case .named(let named) = stored.name, let shown = RoomCopy.profileName(.found(named)) {
            name = shown
        }
        return (name, stored.photo.uri)
    }

    /// A new read of the pushed page's person: the name and photo the conversation's member event states for them and
    /// the time zone their profile shares; the page is drawn again and a new photo asked for.
    func pushedPersonChanged(_ stored: StoredMemberProfile, _ profile: ServerProfile, of user: UserId, in session: AccountSession) {
        guard let page = details.personPage, page.content.userID == user.rawValue else {
            return
        }
        if case .found = profile.lookup {
            details.timeZones[user] = profile.timeZone
        }
        var next = page.content
        if case .named(let name) = stored.name {
            next = next.with(name: MenuText.name(name))
        }
        if let uri = stored.photo.uri {
            requestProfilePhoto(uri, in: session)
            if let image = details.images[DetailsPhotoKey(uri: uri, size: .full)] {
                next = next.with(photo: .photo(image))
            }
        }
        let presence = Self.profilePresence(of: user, in: session)
        next = next.with(presence: presence.line, status: presence.status, localTime: localTime(of: user))
        let unavailable = Self.serverUnavailable(profile.lookup, keeping: next.serverUnavailable)
        if unavailable != next.serverUnavailable {
            next = DetailsPlan.personPage(
                of: user, name: next.name, own: session.surface.account.userId, account: session.capabilities.current,
                offersMessage: next.buttons.contains(.message), presence: next.presence, status: next.status, localTime: next.localTime,
                trust: trust(of: user), serverUnavailable: unavailable).with(photo: next.photo)
                .with(sharedConversationsCount: sharedConversationsCount(for: user))
        }
        if next != page.content {
            page.show(next)
        }
        followLocalTime(in: session)
    }

    /// What a control of the person panel asks: Message, Verify and the panel's close and back act on the person here;
    /// the rest go to the details of the conversation the panel belongs to, where there is one.
    private func handlePersonPanel(_ command: DetailsCommand, of user: UserId, in session: AccountSession) {
        switch command {
        case .close:
            closeDetailsOrRightCard()
        case .back:
            details.panel?.pop()
        case .message:
            closeDetails()
            openDirectMessage(with: user, in: session)
        case .verify:
            guard details.panel?.content.serverUnavailable != true else {
                return
            }
            verify(user, name: details.panelPerson.map { $0.user == user ? $0.name : user.rawValue } ?? user.rawValue, in: session)
        case .sharedConversations:
            pushSharedConversations(with: user, in: session)
        case .setStatus:
            openStatusSettings(nil)
        case .editOwnProfile:
            openSettings(.account(session.surface.key, tab: .accountInformation))
        default:
            if let room = details.room {
                handleDetails(command, room: room, person: user)
            }
        }
    }

    /// The person page's content in the panel: the person's photo once it arrived (the default avatar until then and
    /// without one), their presence line and status message, Message where the account can start a direct chat, Verify
    /// where it can verify, no conversation rows.
    func personPanelContent(of user: UserId, name: String, in session: AccountSession) -> ProfileContent {
        let account = session.capabilities.current
        let photo = details.panelPerson.flatMap { $0.user == user ? $0.photo : nil }.flatMap { details.images[DetailsPhotoKey(uri: $0, size: .full)] }
        let presence = Self.profilePresence(of: user, in: session)
        return DetailsPlan.personPage(
            of: user, name: name, own: session.surface.account.userId, account: account, photo: photo,
            offersMessage: offersProfileMessage(to: user, in: session), presence: presence.line, status: presence.status,
            localTime: localTime(of: user), trust: trust(of: user), serverUnavailable: details.panelPerson?.serverUnavailable ?? false,
            lookAlike: details.panelPerson.flatMap { $0.user == user ? $0.lookAlike : nil }, statusOffered: session.showOnline != .notKeptByServer)
            .with(sharedConversationsCount: sharedConversationsCount(for: user))
    }

    /// An account may create a new chat, or the details already know a guest can open an existing one.
    func offersProfileMessage(to person: UserId, in session: AccountSession) -> Bool {
        person != session.surface.account.userId && (session.capabilities.current.availability(of: .startDirectChat) == .offered
            || (details.owner === session && details.guestMessageAvailability[person] == true))
    }

    /// Reads existing chats before the Members menu or the person page needs their Message action.
    func readGuestMessageAvailability(for people: Set<UserId>, in session: AccountSession) {
        guard session.capabilities.current.tokenAccess == .guest, details.owner === session else { return }
        let readers = session.surface.links
        let own = session.surface.account.userId
        let unread = Set(people.filter { $0 != own && details.guestMessageAvailability[$0] == nil && !details.guestMessageReads.contains($0) })
        guard !unread.isEmpty else { return }
        details.guestMessageReads.formUnion(unread)
        let ticket = details.ticket
        session.ui.spawn { [weak self, weak session] _ in
            let available = await readers.directPeers(in: unread)
            guard let self, let session, self.details.owner === session, self.details.ticket == ticket else { return }
            self.details.guestMessageReads.subtract(unread)
            guard let available else { return }
            for person in unread {
                self.details.guestMessageAvailability[person] = available.contains(person)
            }
            if let page = self.details.personPage, let user = try? UserId(page.content.userID), available.contains(user) {
                page.show(page.content.withMessageAction())
            }
            if let user = self.details.panelPerson?.user, available.contains(user) {
                self.redrawDetails(in: session)
            }
        }
    }

    /// Follows the account's presence reports while the profile panel of `user` is open: a change of their presence or
    /// status message draws the panel again.
    func followPanelPresence(of user: UserId, in session: AccountSession) {
        details.panelPresence = EphemeralWatch(session: session) { [weak self, weak session] in
            guard let self, let session, self.session === session, let panel = self.details.panel, panel.content.userID == user.rawValue else {
                return
            }
            let now = Self.profilePresence(of: user, in: session)
            guard panel.content.presence != now.line || panel.content.status != now.status else {
                return
            }
            self.redrawDetails(in: session)
        }
    }

    /// The profile card of `user` at `point` of the window's content (3.13.3, Slack's `people/023`): the name and photo
    /// of one stored member event (that of `room`, the conversation the person was clicked in, else the shown
    /// conversation's, when it holds one: a sender clicked in a thread or result of another room is named as there), "(you)"
    /// on the user's own, the presence and status the runtime holds, Message and View Profile; it asks the server
    /// nothing. Message opens the one-to-one conversation (or New Message), View Profile the person page in the profile
    /// panel; either closes the card. The card is one of the account's: its scope closes it when the account leaves, and
    /// a read that ends after that shows none. Only the card asked for last shows: a read that lands after a later card
    /// was asked for shows nothing.
    package func showProfileCard(of user: UserId, in session: AccountSession, at point: CGPoint, clickedIn clicked: RoomId? = nil) {
        closeProfileCard()
        guard let host = window?.contentView, host.bounds.contains(point) else { return }
        let origin = ProfileCardOrigin(account: session.surface.key, room: session.shownRoom)
        details.cardOrigin = origin
        let reading = details.cardReading
        let room = clicked ?? session.shownRoom
        let extras = askCardExtras(of: user, in: session, guest: session.capabilities.current.tokenAccess == .guest)
        session.ui.spawn { [weak self, weak session, weak host] ui in
            guard let session, let read = await self?.readProfileCard(of: user, in: session, room: room, extras: extras, still: { [weak self, weak session] in
                guard let self, let session else { return false }
                return self.session === session && self.details.cardReading == reading && session.shownRoom == origin.room
            }), let self else {
                return
            }
            let content = read.content
            let photo = read.photo
            let card = ProfileCardController(content: content) { [weak self, weak session] command in
                guard let self, let session else {
                    return
                }
                self.closeProfileCard()
                self.act(on: command, about: user, in: session, room: room)
            }
            if let photo {
                // The photo is asked for before the card shows, which waits for it a moment (the loading wait), so a
                // person whose photo is at hand shows it in the card's first frame, never the default avatar a frame
                // before it (the owner's report of 2026-11-18, "the app seems to be full of these flickers").
                self.statistics.profilePhotos.append(photo)
                if let picture = self.showCardPhoto(photo, on: card, in: session) {
                    self.details.cardPhoto = picture
                }
                await self.waitForTheCardsPhoto(card)
            }
            guard self.session === session, self.details.cardReading == reading, session.shownRoom == origin.room,
                let host, self.window?.contentView === host, host.bounds.contains(point)
            else { return }
            // Slack's own card (`people/024`): 8 pt corners, a 1 pt edge and the card's shadow, no arrow and no
            // system popover material.
            let popover = CardPopover(content: card)
            let slot = PresentationSlot()
            // The scope's one close path: the card closing itself (a click outside, Escape) or the departure closing
            // it releases the card, its popover and its photo, not only the next card or panel.
            slot.presentation = ui.show(
                popover, relativeTo: CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2), of: host, placement: .trailing, as: .profileCard
            ) { [weak self] in
                guard let self, let shown = slot.presentation, self.details.cardPresentation === shown else {
                    return
                }
                self.closeProfileCard()
            }
            guard let presentation = slot.presentation else {
                return
            }
            self.details.card = card
            self.details.cardPopover = popover
            self.details.cardPresentation = presentation
            self.statistics.profileCards.append(user)
        }
    }

    /// What a button of a profile card asks, about `user` as named in `room`.
    func act(on command: ProfileCardCommand, about user: UserId, in session: AccountSession, room: RoomId?) {
        switch command {
        case .message: openDirectMessage(with: user, in: session)
        case .viewProfile: openPersonPanel(of: user, in: session, namedIn: room)
        case .setStatus: openStatusSettings(nil)
        case .uploadPhoto: openSettings(.account(session.surface.key, tab: .accountInformation))
        }
    }

    /// Reads what `user`'s profile card shows in `room` (3.13.3): their stored name and photo, their trust, their role there,
    /// whether the account can message them, and the presence and time zone `extras` asked for; nil once `still` says the
    /// card is no longer wanted.
    func readProfileCard(
        of user: UserId, in session: AccountSession, room: RoomId?, extras: ProfileCardExtras, still: @escaping @MainActor () -> Bool
    ) async -> (content: ProfileCardContent, photo: MxcUri?)? {
        let landing = profileCardRead
        let me = session.surface.account.userId
        let account = session.capabilities.current
        let relay = session.surface.ephemeral
        let readers = session.surface.readers
        let links = session.surface.links
        let guest = account.tokenAccess == .guest
        // Read again once when the store was busy for a moment: a failed read shows the bare user ID and no seal (Y-57).
        let read = await StoreReadRetry.once {
            try await readers.read { snapshot throws(StoreFailure) in
                var role: RoomRole?
                if let room, case .known(let known) = try RoomFacts(account: me).capabilities(of: room, in: snapshot).role(of: user) {
                    role = known
                }
                return (try StoredMemberNames.shown(of: user, in: room, snapshot: snapshot), try PeopleTrust.person(user, in: snapshot), role)
            }.value
        }
        let stored = read?.0
        let trust = user == me ? PersonTrust.unverified : read?.1 ?? .unverified
        let hasChat: Bool
        if guest, user != me, case .existing = await links.directChat(with: user) {
            hasChat = true
        } else {
            hasChat = false
        }
        await landing(user)
        guard still() else {
            return nil
        }
        var name = user.rawValue
        if case .named(let named)? = stored?.name, let shown = RoomCopy.profileName(.found(named)) {
            name = shown
        }
        let photo = stored?.photo.uri
        await self.waitForTheCardsExtras(extras)
        guard still() else {
            return nil
        }
        let report = relay.snapshot().presence[user]
        let presence = Self.presenceMark(of: report, guest: guest)
        let local = Self.localTime(in: extras.zone, at: TimeFormatter.date(of: self.parts.echoClock.now()), locale: self.parts.locale)?.time
        // The person's role in the conversation the card opened from, as the Members list words it (C-431).
        let role: String? =
            switch read?.2 {
            case .creator?: L10n.detailsRoleCreator()
            case .admin?: L10n.detailsRoleAdmin()
            case .moderator?: L10n.detailsRoleModerator()
            case .member?, nil: nil
            }
        let content = ProfileCardContent(
            name: name, userID: user.rawValue, avatar: .defaultAvatar(userID: user), isVerified: trust.isVerified, presence: presence,
            status: guest ? nil : report?.statusMessage, localTime: local,
            offersMessage: user != me && (hasChat || account.availability(of: .startDirectChat) == .offered), isYou: user == me, role: role)
        return (content, photo)
    }

    /// The steps of the profile card's wait for its photo, and each step's length: the loading wait at most (C38,
    /// 150 ms), after which the card shows with the default avatar and takes the photo when it comes.
    static let cardPhotoWait = (steps: 15, step: Duration.milliseconds(10))

    /// Asks, as the card of `user` opens, for what the window does not hold yet: their presence when sync never reported
    /// it (none for a guest's account, PN 10) and the time zone their profile shares when no open details read it (C-431,
    /// C-337); the card waits for both as long as for its photo, and a later card finds them held.
    func askCardExtras(of user: UserId, in session: AccountSession, guest: Bool) -> ProfileCardExtras {
        let extras = ProfileCardExtras()
        let reads = session.surface.presence
        if guest || session.surface.ephemeral.snapshot().presence[user] != nil {
            extras.presenceAnswered = true
        } else {
            session.ui.spawn { _ in
                _ = await reads.refresh(user)
                extras.presenceAnswered = true
            }
        }
        if details.owner === session, let zone = details.timeZones[user] {
            extras.zone = zone
            extras.zoneAnswered = true
        } else {
            session.ui.spawn { [weak self, weak session] _ in
                if let session, case .found(let zone) = await session.sharedTimeZone(of: user) {
                    extras.zone = zone
                    if let self, self.details.owner === session {
                        self.details.timeZones[user] = zone
                    }
                }
                extras.zoneAnswered = true
            }
        }
        return extras
    }

    /// Waits until both of the card's reads in `extras` were answered, for `cardPhotoWait` at most.
    private func waitForTheCardsExtras(_ extras: ProfileCardExtras) async {
        let clock = OpenedClock.continuous(of: parts.time)
        for _ in 0..<Self.cardPhotoWait.steps {
            if extras.presenceAnswered, extras.zoneAnswered {
                return
            }
            do throws(CancellationError) {
                try await clock.sleep(for: Self.cardPhotoWait.step)
            } catch {
                return
            }
        }
    }

    /// Waits until `card` shows its person's photo, for `cardPhotoWait` at most.
    func waitForTheCardsPhoto(_ card: ProfileCardController) async {
        let clock = OpenedClock.continuous(of: parts.time)
        for _ in 0..<Self.cardPhotoWait.steps {
            if case .photo = card.photo {
                return
            }
            do throws(CancellationError) {
                try await clock.sleep(for: Self.cardPhotoWait.step)
            } catch {
                return
            }
        }
    }

    /// Closes the profile card, if one is open, and releases it, its popover and its photo.
    package func closeProfileCard() {
        details.cardReading &+= 1
        details.cardOrigin = nil
        let presentation = details.cardPresentation
        details.cardPresentation = nil
        presentation?.end()
        let popover = details.cardPopover
        details.cardPopover = nil
        details.card = nil
        details.cardPhoto?.cancel()
        details.cardPhoto = nil
        popover?.close()
    }

    /// The popover card holding the profile card, while one is open (tests close it, as a click outside it does).
    package var profileCardPopover: CardPopover? {
        details.cardPopover
    }

    /// Shows the person's photo `uri` on `card` once it is decoded at the card's photo size, from the media repository of
    /// `session`, the account the card shows the person for, as every avatar is (MEDIA-05); the default avatar shows
    /// until then. Returns the read to keep while the card shows, nil when the photo was at hand.
    func showCardPhoto(_ uri: MxcUri, on card: ProfileCardController, in session: AccountSession) -> PersonPicture? {
        if details.owner === session, let image = details.images[DetailsPhotoKey(uri: uri, size: .full)] {
            card.show(photo: image)
            return nil
        }
        let photos = session.profilePhotos
        let pixels = Int((ProfileCardController.photoSide * (window?.backingScaleFactor ?? 2)).rounded(.up))
        let picture = PersonPicture()
        picture.changed = { [weak card] state in
            if let image = state.pixels {
                card?.show(photo: image)
            }
        }
        picture.observe(uri, pixels: pixels, from: photos)
        return picture
    }
}

/// The window's selected surface when someone opened a profile card.
nonisolated struct ProfileCardOrigin: Sendable {
    /// The account whose window accepted the click.
    let account: AccountKey
    /// The shown conversation, if any, when the person was clicked.
    let room: RoomId?
}

extension MainWindowController {
    /// The presence line and status message a profile shows for `user` (3.13.3, 3.13.12): Online or Away from the
    /// runtime's latest report, as Slack's profile shows the presence under the name, and the report's status message;
    /// neither for a guest's account, which receives no presence, nor on a server that has presence switched off, which
    /// reports everyone offline (never a guessed "Away").
    static func profilePresence(of user: UserId, in session: AccountSession) -> (line: DetailsPresence?, status: String?) {
        let guest = session.capabilities.current.tokenAccess == .guest
        let report = guest || session.showOnline == .notKeptByServer ? nil : session.surface.ephemeral.snapshot().presence[user]
        return (profileLine(of: report?.state.map(PresenceState.init(wireValue:))), report?.statusMessage)
    }

    /// The presence line of a reported `state` (3.13.12): Online while online, and Away for anyone reported but not
    /// active, `offline` included, as Slack's profile reads "Away" for everyone who is not active; no line while no state
    /// was reported or for a state a later spec adds.
    static func profileLine(of state: PresenceState?) -> DetailsPresence? {
        switch state {
        case .online?: .online
        case .unavailable?, .offline?: .away
        case .unknown?, nil: nil
        }
    }

    /// The Local Time line of a person who shares `zone`, at `now` in `locale` ("8:59 PM", 3.13.13), with how far their
    /// zone is ahead of `mine`, the Mac's, at that moment; none when the zone is not shared or not one the Mac knows.
    package static func localTime(in zone: SharedTimeZone?, at now: Date, locale: Locale, mine: TimeZone = .autoupdatingCurrent) -> ProfileLocalTime? {
        guard case .shared(let zone)? = zone else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let time = now.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: zone))
        let ahead = (zone.secondsFromGMT(for: now) - mine.secondsFromGMT(for: now)) / 60
        return ProfileLocalTime(time: time, minutesAhead: ahead)
    }

    /// The Local Time line of `user` now, from the time zone their profile shares, as last read.
    func localTime(of user: UserId) -> ProfileLocalTime? {
        Self.localTime(in: details.timeZones[user], at: TimeFormatter.date(of: parts.echoClock.now()), locale: parts.locale)
    }

    /// Keeps a shown Local Time line current (3.13.13): while the details show a person who shares a time zone, the
    /// window's clock wakes it at each minute's turn and the profile is drawn again with the time then. The tick is the
    /// details' and ends when they close; on a test's manual clock it waits for the clock to be advanced.
    func followLocalTime(in session: AccountSession) {
        guard details.localTimeTick == nil, details.timeZones.values.contains(where: { if case .shared = $0 { true } else { false } }) else {
            return
        }
        let tick = ModelTasks(census: session.surface.feed.census)
        details.localTimeTick = tick
        let clock = parts.echoClock
        tick.spawn { [weak self, weak session, weak tick] in
            while !Task.isCancelled {
                let now = clock.now()
                let next = ServerInstant(milliseconds: (now.milliseconds / 60_000 + 1) * 60_000)
                do {
                    try await clock.sleep(until: next)
                } catch {
                    return
                }
                guard let self, let session, let tick, self.details.localTimeTick === tick else {
                    return
                }
                self.redrawDetails(in: session)
                self.refreshPersonPage(in: session)
            }
        }
    }

    /// Reads the time zone `user` shares (`m.tz`, only from a v1.16 server, 3.13.13) for the open profile panel or
    /// person page, which shows their local time once it arrives; nothing once those details closed.
    func readTimeZone(of user: UserId, in session: AccountSession) {
        let ticket = details.ticket
        session.ui.spawn { [weak self, weak session] _ in
            guard let session else {
                return
            }
            let lookup = await session.sharedTimeZone(of: user)
            guard let self, self.details.ticket == ticket, case .found(let zone) = lookup else {
                return
            }
            self.details.timeZones[user] = zone
            self.redrawDetails(in: session)
            self.refreshPersonPage(in: session)
            self.followLocalTime(in: session)
        }
    }

    /// Draws the person page pushed in the sheet again with the presence, status message and local time held now
    /// (3.13.12), as the profile panel follows them: a later presence report or the person's time zone arriving.
    func refreshPersonPage(in session: AccountSession) {
        guard let page = details.personPage, let user = try? UserId(page.content.userID) else {
            return
        }
        let presence = Self.profilePresence(of: user, in: session)
        let next = page.content.with(presence: presence.line, status: presence.status, localTime: localTime(of: user))
        guard next != page.content else {
            return
        }
        page.show(next)
    }

    /// The trust of the person page pushed inside the sheet changed (3.14.5): it is built again with the seal and the
    /// Verified row, or Verify…, keeping the photo, presence and local time it shows.
    func pushedPersonPageTrustChanged(_ page: ProfileBodyView, of user: UserId, in session: AccountSession) {
        let account = session.capabilities.current
        let shown = page.content
        let rebuilt = DetailsPlan.personPage(
            of: user, name: shown.name, own: session.surface.account.userId, account: account,
            offersMessage: shown.buttons.contains(.message), presence: shown.presence, status: shown.status, localTime: shown.localTime,
            trust: trust(of: user), serverUnavailable: shown.serverUnavailable)
        page.show(rebuilt.with(photo: shown.photo).with(sharedConversationsCount: sharedConversationsCount(for: user)))
    }

    /// The mark a person's presence `report` draws (C29): Slack's dot while online, its ring while away, nothing while
    /// offline, unreported, or seen by a guest, which receives no presence.
    static func presenceMark(of report: PresenceReport?, guest: Bool) -> PresenceMark? {
        PresenceMark(guest ? .guestAccount : .person(report?.state.map(PresenceState.init(wireValue:))))
    }

    /// The Members tab's presence for `session`'s account: each call reads the runtime's reports once and returns the
    /// lookup of a member's presence, the dot after their name, and their status message, which the row's tooltip and
    /// label give; none for a guest's account, nor on a server that has presence switched off.
    static func memberPresence(in session: AccountSession) -> @MainActor () -> (UserId) -> DetailsMemberPresence? {
        let relay = session.surface.ephemeral
        let guest = session.capabilities.current.tokenAccess == .guest
        return { [weak session] in
            let reports = guest || session?.showOnline == .notKeptByServer ? [:] : relay.snapshot().presence
            return { user in
                guard let report = reports[user] else {
                    return nil
                }
                let presence: DetailsPresence? =
                    switch presenceMark(of: report, guest: guest) {
                    case .online?: .online
                    case .away?: .away
                    case nil: report.state == "offline" ? .offline(L10n.profileMenuOffline()) : nil
                    }
                return DetailsMemberPresence(presence: presence, status: report.statusMessage)
            }
        }
    }
}

/// Wakes `changed` after each batch of the account's presence and typing reports while it lives (the relay of
/// `AccountEphemeral`, which wakes on every lease's changes); its listener is counted in the account feed's census, so a
/// scene at rest has heard every report.
@MainActor
final class EphemeralWatch {
    /// The listener.
    private let tasks: ModelTasks

    /// Follows `session`'s account.
    init(session: AccountSession, changed: @escaping @MainActor () -> Void) {
        tasks = ModelTasks(census: session.surface.feed.census)
        let changes = session.surface.ephemeral.changes()
        tasks.spawn {
            for await _ in changes {
                changed()
            }
        }
    }
}

/// The person whose page the profile panel shows, when it shows one rather than the one-to-one conversation's person.
struct PanelPerson: Equatable {
    /// The person.
    let user: UserId
    /// Their name as last looked up, the user ID until then.
    let name: String
    /// Their photo, as a stored member event of theirs states it; nil until read and without one.
    let photo: MxcUri?
    /// Whether the last completed lookup reported a failure.
    let serverUnavailable: Bool
    /// The person they look like, when they are from another server (`PersonAsides.lookAlike`); nil otherwise.
    let lookAlike: LookAlike?

    /// The last identity and read state for the panel.
    init(user: UserId, name: String, photo: MxcUri?, serverUnavailable: Bool = false, lookAlike: LookAlike? = nil) {
        self.lookAlike = lookAlike
        self.user = user
        self.name = name
        self.photo = photo
        self.serverUnavailable = serverUnavailable
    }
}

/// A person page's name and photo read before it opened (`MainWindowController.openPersonPanel`): the photo's address,
/// and its image when it was decoded in time.
struct PrefetchedPerson {
    /// The name the page shows.
    let name: String
    /// The photo the person's profile names, if any.
    let photo: MxcUri?
    /// The photo decoded, when it arrived before the page opened.
    let image: CGImage?
}

/// The first image a photo subscription delivered, while a person page waits for it before it opens.
final class PhotoArrival {
    /// The first image delivered, if any.
    var image: CGImage?
}

/// What a profile card asked for as it opened (`askCardExtras`): whether the presence read was answered, and the time
/// zone the person's profile shares once read.
@MainActor
final class ProfileCardExtras {
    /// Whether the person's presence is held or was asked and answered.
    var presenceAnswered = false
    /// Whether the time zone was found held or was asked and answered.
    var zoneAnswered = false
    /// The time zone the person's profile shares, when one was found.
    var zone: SharedTimeZone?
}
