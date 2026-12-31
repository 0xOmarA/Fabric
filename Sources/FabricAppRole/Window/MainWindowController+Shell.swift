internal import FabricComponents
package import AppKit
package import FabricAccount
internal import FabricAPI
internal import FabricE2EE
package import FabricCore
package import FabricNotify
package import FabricPresentation
package import FabricProtocol
internal import FabricRuntime
package import FabricStore
internal import FabricStrings
package import FabricSync
package import FabricUI
internal import FabricVoIP
internal import os

/// The window shell's state (DESIGN.md 3.3, 3.29, CR-W14-24): the title, the conversation header and the toolbar follow
/// the shown conversation, and the View, Conversation and Help menus ask the window, as they open, which gated items to
/// draw and how the items that flip are titled.
///
/// The shown conversation's facts (its name, the account's membership, the room's tags, the placing fact, the
/// notification setting, the header's facts) are read from the store in one snapshot when a conversation is shown and
/// again at every commit of the account's feed while it stays shown, so a rename, a tag set on another device or a member
/// joining shows after the sync that brings it. The header and title name the new conversation from its list row
/// while its facts are read (3.7.3).
extension MainWindowController: MenuBarFacts {
    /// Read the window and sidebar once per menu pass.
    package func menuAppearance() -> @MainActor (MenuBarItem) -> MenuItemAppearance {
        let image = MediaViewer.showing(in: window)?.zoomsAnImage
        let rules = menuRules
        return { item in
            if let image, let zoom = Self.viewerZoomAppearance(of: item, imageShown: image) { return zoom }
            return rules.appearance(of: item)
        }
    }

    /// View's text size items while the media viewer shows (DESIGN.md C71): Zoom In, Zoom Out and Actual Size of the
    /// picture, which they act on; absent for a video, which has no zoom; nil for any other item.
    static func viewerZoomAppearance(of item: MenuBarItem, imageShown: Bool) -> MenuItemAppearance? {
        guard case .action(let action) = item else {
            return nil
        }
        let title: String
        switch action {
        case .makeTextBigger: title = L10n.mediaViewerZoomIn()
        case .makeTextSmaller: title = L10n.mediaViewerZoomOut()
        case .makeTextActualSize: title = L10n.mediaViewerActualSize()
        default: return nil
        }
        return imageShown ? .titled(title) : .absent
    }

    /// The rules over the window's facts now.
    package var menuRules: ConversationMenuRules {
        ConversationMenuRules(facts: menuFacts)
    }

    package var readMenuCommand: MenuCommand? {
        guard let session, let room = session.shownRoom, case .joined = conversation else { return nil }
        return .setRead(account: session.surface.key, room: room, read: shownReadState != .read)
    }

    /// The window's facts now.
    package var menuFacts: WindowMenuFacts {
        WindowMenuFacts(
            capabilities: session?.capabilities.current ?? .member, conversation: roomBrowser == nil ? conversation : .none, calls: callActivity,
            connection: session?.health.isOffline == true ? .offline : .online,
            callHasVideo: session.flatMap { session in session.shownRoom.flatMap { session.calls.coordinator.hasVideo(in: $0) } } ?? false,
            panes: MenuPanes(listPaneShown: signInPage == nil && !split.listItem.isCollapsed, detailsOpen: details.form != .none || details.opening != nil),
            read: shownReadState, person: verifiablePerson.map { $0.name ?? $0.user.rawValue },
            spaces: workspaceShortcutNames,
            favourites: favouriteNames, messageSends: messageSends)
    }

    /// What the shown room's power rules say of the message items' sends, from the rules the transcript the items act on
    /// has read (3.29.4), by the rule the message menu and the hover bar follow (`RowRoomCapabilities.allows(_:)`), so
    /// every surface offers the same actions under the same facts (3.8.5).
    package var messageSends: MessageSends {
        guard let model = messageTimeline.model else {
            return MessageSends()
        }
        let room = RowRoomCapabilities.read(model.roomCapabilities.current)
        return MessageSends(messageRefused: !room.allows(.reply), reactionRefused: !room.allows(.react))
    }

    /// The account's calls as 3.29's call states read them; a call ringing for the user carries what the ring offers
    /// (`CallSurfaceCoordinator.response(for:)`, the rule the ring mirror and Window › Answer Call read), so where the room
    /// refuses `m.call.answer` or the account cannot send the header shows no Join, and offline its Join is disabled.
    package var callActivity: AccountCallActivity {
        guard let session else {
            return .none
        }
        let shown = session.shownRoom
        if let room = shown, let call = session.calls.live[room] {
            switch call.phase.activity {
            case .waiting:
                return .inThisConversation(.ringingForUser(session.calls.coordinator.response(for: room)))
            case .active: return .inThisConversation(.underWay)
            case .finished: break
            }
        }
        let elsewhere = session.calls.live.contains { room, snapshot in room != shown && snapshot.phase.activity != .finished }
        return elsewhere ? .elsewhere : .none
    }

    /// The docked call bar for the account's calls now (3.25.2), and the header's call button when its state changed: the
    /// coordinator calls this after every change of its surfaces, each second of a connected call's duration included, so
    /// the rest of the shell is not redrawn every second, and the toolbar, which draws nothing for a call, is not touched.
    func refreshCallSurfaces() {
        applyCallSurfaces()
        if let shown = shownCallItem, shown != drawnCallItem {
            refreshShell()
        }
    }

    /// Shows the docked call bar for the account's calls now, and tells the timeline which call is under way in each
    /// room, so the shown room's row of that call's start draws as live.
    private func applyCallSurfaces() {
        let live = session?.calls.live.filter { $0.value.phase.activity != .finished } ?? [:]
        timeline.liveCalls = live.mapValues(\.call.call)
        let call = dockedCall()
        showCallBar(call?.bar) { [weak owner = call?.owner] control in
            owner?.capsulePressed(control)
        }
    }

    /// Shows the docked call bar for `content` along the window's foot, its presses going to `onPress`, or takes it
    /// away with `nil` (3.25.2): it fades in and out over `quick`, and the rail, the list pane and the cards make room
    /// for it over `standard`, at once under Reduce Motion.
    package func showCallBar(_ content: CallCapsuleContent?, onPress: @escaping (CallControl) -> Void) {
        let shown = shell.dockBar as? CallCapsuleView
        guard let content else {
            if let shown {
                moveDockBar(nil, leaving: shown)
            }
            return
        }
        if let shown {
            shown.onPress = onPress
            shown.show(content)
            return
        }
        let bar = CallCapsuleView(content: content, onPress: onPress)
        moveDockBar(bar, leaving: nil)
    }

    /// Puts `bar` at the window's foot in place of `leaving`, with 3.25.2's motion.
    private func moveDockBar(_ bar: CallCapsuleView?, leaving: CallCapsuleView?) {
        let options = shell.options.options
        let split = shell.split.view
        let before = split.bounds
        shell.dockBar = bar
        shell.view.layoutSubtreeIfNeeded()
        if let bar {
            bar.wantsLayer = true
            let fade = FabricMotion.animation(for: .quick, property: .opacity, options: options)
            fade.fromValue = 0
            fade.toValue = 1
            bar.layer?.add(fade, forKey: AnimatedProperty.opacity.rawValue)
        }
        if let leaving {
            leaving.leave()
            shell.field.addSubview(leaving)
            leaving.wantsLayer = true
            let fade = FabricMotion.animation(for: .quick, property: .opacity, options: options)
            fade.fromValue = 1
            fade.toValue = 0
            fade.delegate = DockBarRemoval(leaving)
            leaving.layer?.add(fade, forKey: AnimatedProperty.opacity.rawValue)
        }
        if options.motion != .reduced, let layer = split.layer {
            let move = FabricMotion.animation(for: .standard, property: .bounds, options: options)
            move.fromValue = NSValue(rect: before)
            move.toValue = NSValue(rect: split.bounds)
            layer.add(move, forKey: AnimatedProperty.bounds.rawValue)
        }
    }

    /// The header's call button as the shell last drew it.
    var shownCallItem: CallToolbarItem? {
        header.content?.call
    }

    /// Where the ring mirror sits (3.25.3): a child panel of this window at the foot of the list pane, 8 pt after the rail
    /// and 8 pt above the list pane's bottom edge (also while the list pane is collapsed), while the window is open, not
    /// minimised and on the active Space; otherwise the screen's bottom trailing corner. "After the rail" follows the
    /// shell's direction: in a right-to-left language the rail is at the window's right edge and the mirror sits to its
    /// left.
    func ringAnchor() -> RingMirrorAnchor {
        guard let window else {
            return .screen
        }
        let presence = presence()
        let minimised = presence.minimised ?? window.isMiniaturized
        let onActiveSpace: Bool
        if let fact = presence.shownOnActiveSpace {
            onActiveSpace = fact
        } else if case .onScreen = parts.presentation {
            onActiveSpace = window.isVisible && window.isOnActiveSpace
        } else {
            onActiveSpace = true
        }
        guard !minimised, onActiveSpace else {
            return .screen
        }
        shell.view.layoutSubtreeIfNeeded()
        let rail = shell.rail.convert(shell.rail.bounds, to: nil)
        let split = shell.split.view.convert(shell.split.view.bounds, to: nil)
        let footer = windowHealth.footer
        let shown = !footer.lines.isEmpty && !footer.isHiddenOrHasHiddenAncestor && footer.isDescendant(of: shell.view)
        let footerTop = shown ? footer.convert(footer.bounds, to: nil).maxY : split.minY
        let direction = shell.field.userInterfaceLayoutDirection
        return .window(window, origin: RingMirrorAnchor.listPaneFoot(rail: rail, footerTop: footerTop, direction: direction))
    }

    /// The header's facts of the shown conversation, once read.
    package var headerFacts: StoredHeaderFacts? {
        guard let shownFacts, shownFacts.room == session?.shownRoom else {
            return nil
        }
        return shownFacts.header
    }

    /// Starts following the shown conversation's facts (or stops, with none shown), and brings the shell up to date.
    /// The menu's facts are cleared at once when another conversation is shown, so no item acts on the conversation shown
    /// before with its facts; the header and the title name the new conversation at once from its list row, and take the
    /// parts its facts decide once they are read (`showHeaderWhileReading`). Find in Conversation's scope
    /// lasts only while its conversation is shown: another conversation or none puts the search field back on the whole
    /// account (3.6.1), unless the results are open (a chosen result shows beside them while the field keeps the
    /// conversation search started in); another account's search starts afresh (`configureSearch(for:)`).
    func followShownConversation() {
        // An immediate second navigation can supersede Home's local read.
        // Keep Activity at its original width until the chosen room is here.
        if activitySourceShown, session?.listView.tab != .mentions { showActivityFeed(false) }
        // Slack's menus close on any navigation.
        if menuCardRoom != session?.shownRoom {
            MenuCard.showing(in: window)?.close(.cancelled)
            threadOpeningPreparation?.cancel()
            threadOpeningPreparation = nil
        }
        menuCardRoom = session?.shownRoom
        if let curtain = paneCurtain, curtain.room != session?.shownRoom {
            liftPaneCurtain()
        }
        if search?.previewing != true {
            // A conversation shown otherwise than by choosing a search result (the list, a link, a notification, Return
            // on a result) is opened for real: a preview, if one showed, has ended.
            publisher.showsSearchPreview = false
        }
        if unchosenRoom != session?.shownRoom {
            unchosenRoom = nil
        }
        conversationWatch = nil
        if !showsActivityFeedOnly { showMessagesTab() }
        // The search presenter hides the side card for a preview and restores
        // it on Escape. Keep its editor, selection and draft alive under it.
        if search?.previewing != true {
            closeDetailsOfAnotherConversation()
            closeThreadOutsideShownRoom()
        }
        closePromptsOfAnotherConversation()
        closeViewerOutsideShownRoom()
        // The same conversation shown again (a New Message draft closing over it, Escape restoring it) keeps the facts
        // it was read with while they are read again: clearing them refused View › Show Details and every other
        // conversation item without a word until the read ended, so the first ⌥⌘I after a draft closed did nothing.
        if let session, let room = session.shownRoom, shownFacts?.room != room {
            shownFacts = session.preparedHeader(for: room)
        }
        conversation = shownFacts.flatMap { $0.room == session?.shownRoom ? $0.menu : nil } ?? .none
        guard let session, let room = session.shownRoom else {
            liftPaneCurtain()
            shownFacts = nil
            peopleTrust = nil
            followPins(of: nil, in: nil)
            refreshShell()
            return
        }
        followPeopleTrust(of: room, in: session)
        followPins(of: room, in: session)
        conversationWatch = ConversationWatch(session: session, room: room) { [weak self, weak session] facts in
            guard let self, let session, self.session === session, session.shownRoom == room else {
                return
            }
            self.conversation = facts.menu
            self.shownFacts = facts
            self.statistics.conversationReads += 1
            self.refreshShell()
            self.liftPaneCurtainIfReady()
        }
        refreshShell()
    }

    /// Follows the trust of `room`'s people in `session`, unless it is followed already: the header's seal, the profile
    /// and the member rows show it, and each change draws them again (3.14.5).
    private func followPeopleTrust(of room: RoomId, in session: AccountSession) {
        if let watch = peopleTrust, watch.room == room, watch.account == session.surface.key {
            return
        }
        peopleTrust = PeopleTrustWatch(session: session, room: room) { [weak self, weak session] in
            guard let self, let session, self.session === session else {
                return
            }
            self.peopleTrustChanged(in: session)
        }
    }

    /// Someone's trust changed: the header, the open details and their member rows show it.
    private func peopleTrustChanged(in session: AccountSession) {
        refreshShell()
        redrawDetails(in: session)
        details.feed?.trustChanged()
        if let page = details.personPage, let user = try? UserId(page.content.userID) {
            let shown = trust(of: user)
            if page.content.isVerified != shown.isVerified {
                pushedPersonPageTrustChanged(page, of: user, in: session)
            }
        }
    }

    /// Name the visible task in the Window menu and for VoiceOver. Search text and
    /// an unfinished recipient list are private to their fields.
    func refreshWindowTitle() {
        guard let window else { return }
        let title: String
        if lockedSlots.state != .active || session == nil {
            title = AppCopy.windowTitle
        } else if search?.isOpen == true {
            title = L10n.searchResultsLabel()
        } else if newMessage != nil {
            title = L10n.newMessagePaneTitle()
        } else if let page = roomBrowser?.page {
            title = switch page {
            case .directory: L10n.directoriesPageTitle()
            case .preview: L10n.roomPreviewTitle()
            case .space(let page): page.spaceName.isEmpty ? FormsCopy.conversationsTitle : FormsCopy.conversationsIn(page.spaceName)
            case .threads: L10n.threadsPageTitle()
            case .drafts: L10n.draftsPageTitle()
            }
        } else if let activityInbox, pane.tabContent === activityInbox {
            title = L10n.activityInboxTitle()
        } else if session?.shownRoom != nil, let name = header.content?.name, !name.isEmpty {
            title = name
        } else {
            title = AppCopy.windowTitle
        }
        let qualified = session.map { Self.windowTitle(title, of: $0.surface.key, among: signedInAccounts) } ?? title
        if window.title != qualified { window.title = qualified }
    }

    /// The window's title, the conversation header and the toolbar for what the window shows now (3.3.1, 3.3.2, C35).
    func refreshShell() {
        closeNewMessageIfMovedOn()
        guard window != nil else { return }
        defer { refreshWindowTitle() }
        applyCallSurfaces()
        refreshNavigation()
        if let activityInbox, pane.tabContent === activityInbox {
            conversationCard.showsHeader = false
            return
        }
        if lockedSlots.state == .active, threadsPage != nil || draftsPage != nil { return }
        guard let session, let room = session.shownRoom, lockedSlots.state == .active else {
            conversationCard.showsHeader = false
            headerImages.clear()
            peerPresenceWatch = nil
            timeline.introPresence = nil
            return
        }
        guard let facts = shownFacts, facts.room == room else {
            showHeaderWhileReading(room, in: session)
            return
        }
        if let deferred = session.pendingCallMessages.removeValue(forKey: room) {
            informCallResult(deferred, about: room, in: session)
        }
        let name = conversationName(of: room, facts: facts, in: session)
        let me = session.surface.account.userId
        let direct = Self.directPeer(of: facts, me: me)
        let listed = session.list.displayed.first { $0.id == room && $0.directPeer == direct?.user }
        followPeerPresence(direct?.user, of: session)
        let presence = direct.flatMap { session.surface.ephemeral.snapshot().presence[$0.user] }.map {
            PeerPresence(state: $0.state.map(PresenceState.init(wireValue:)))
        }
        headerImages.want(Self.headerPictures(of: facts, me: me), from: session.avatars)
        let content = Self.headerContent(
            name: name, room: room, me: me, facts: facts, capabilities: session.capabilities.current, call: drawnCallItem, peer: presence,
            images: headerImages.images, peerTrust: direct.map { trust(of: $0.user) } ?? .unverified,
            creation: facts.name == nil ? session.creationHeading(for: room) : nil,
            addressLabel: listed?.addressLabel, titleTail: listed?.titleTail)
        header.show(content)
        if let shown = newMessage, !shown.resolving, case .conversation(let destination) = shown.body, destination == room {
            shown.pane.showNotEncrypted(content.notEncrypted, contrast: parts.displayOptions.options.contrast)
        }
        followBesideClose()
        // The direct intro marks the person's presence after their name, as the header marks it on their avatar (C29).
        timeline.introPresence = direct == nil ? nil : content.kindPresence
        retitleThreadCard(from: content, of: room)
        pane.refreshRoomSubject()
        threadCard.roomEncryptionChanged(notEncrypted: content.notEncrypted, in: room)
        conversationCard.showsHeader = true
        selectArrivalTab()
        refreshProfileCall()
    }

    /// The header while the shown conversation's facts are read (3.7.1): the header never names a conversation other
    /// than the one whose messages and message box are shown, so another conversation's header gives way at once to one
    /// that names it as its list row does, with the row's kind and the person's face, the message box's placeholder with
    /// it. Every part the facts decide (the star, the bell, the facepile, the details button, the seal and the
    /// "Not encrypted" badge) is left out, so nothing can be pressed that would do nothing; the star's and the bell's
    /// places are held, empty, where the facts will bring them (a joined conversation on an account that may tag rooms
    /// and set alerts), so the title and Find do not move when they arrive. The call item is the
    /// rule's as it draws now (`drawnCallItem`). Find stays: it needs only the conversation. The matching list row
    /// supplies the picture's address while the header waits, and delivery redraws the header.
    private func showHeaderWhileReading(_ room: RoomId, in session: AccountSession) {
        let item = session.list.displayed.first { $0.id == room }
        let photo = item.flatMap { $0.directPeer == nil ? nil : $0.personAvatar }
        headerImages.want(Set([photo].compactMap(\.self)), from: session.avatars)
        let content = Self.headerWhileReading(
            room, item: item, locale: parts.locale, capabilities: session.capabilities.current,
            call: drawnCallItem, images: headerImages.images, creation: item == nil ? session.creationHeading(for: room) : nil)
        header.show(content)
        pane.refreshRoomSubject()
        conversationCard.showsHeader = true
        selectArrivalTab()
    }

    /// The header for `room` while its facts are read, from its list row `item`: the row's title, kind and person, or no
    /// name at all when the list does not show it (never the room's ID, which would give way to its name a moment later),
    /// no part the facts decide, and the star's and the bell's places held where the
    /// facts will show them (`headerContent`'s rules: a joined conversation, each where
    /// `capabilities` offer it).
    package static func headerWhileReading(
        _ room: RoomId, item: RoomListItem?, locale: Locale, capabilities: AccountCapabilities, call: CallToolbarItem, images: [MxcUri: CGImage],
        creation: CreatedConversationHeading? = nil
    ) -> ConversationHeaderContent {
        let name = item.map { RoomListText.title($0.title, locale: locale) } ?? creation?.name ?? ""
        let kind: HeaderKind
        if let peer = item?.directPeer ?? creation?.peer {
            let photo = item?.personAvatar.flatMap { images[$0] }
            kind = .person(photo.map(AvatarContent.photo) ?? .defaultAvatar(userID: peer))
        } else {
            kind = item?.access == .closed || creation?.publicJoin == false ? .privateRoom : .publicRoom
        }
        let invited = item?.section == .invites
        let joined = item.map { !invited && $0.standing == .member } ?? false
        let held = HeaderHeldPlaces(
            star: joined && capabilities.availability(of: .tagRoom) == .offered,
            bell: joined && capabilities.availability(of: .setRoomNotificationLevel) == .offered)
        return ConversationHeaderContent(
            name: name, kind: kind, star: .absent, notEncrypted: false, members: nil, alerts: .absent,
            tabs: invited || creation != nil ? .messagesOnly : .all, conversation: room.rawValue, details: .none, find: creation == nil, call: call, held: held,
            audience: creation?.audience, listsPeople: (item?.otherMembers ?? 0) > 1, addressLabel: item?.addressLabel, titleTail: item?.titleTail)
    }

    /// Follows the presence of `peer`, the shown one-to-one conversation's person, so the header's presence dot follows
    /// each report and an aged report is read again (3.7.1 item 2); with none, stops following.
    private func followPeerPresence(_ peer: UserId?, of session: AccountSession) {
        guard let peer else {
            peerPresenceWatch = nil
            return
        }
        if let watch = peerPresenceWatch, watch.peer == peer, watch.account == session.surface.key {
            return
        }
        peerPresenceWatch = PeerPresenceWatch(peer: peer, session: session) { [weak self, weak session] in
            guard let self, let session, self.session === session else {
                return
            }
            self.refreshShell()
        }
    }

    /// The header's parts for a conversation `room` named `name`, as `facts` read it, for the account `me` with
    /// `capabilities` (3.7.4's states), its call split button in `call`, the one-to-one person's presence in `peer` and
    /// the members' pictures decoded so far in `images`.
    ///
    /// - The kind follows the join rule, never encryption; a one-to-one conversation shows the person's avatar (their
    ///   picture once decoded, else their monogram) with their presence dot, which a guest, receiving no presence, does
    ///   not show, and no topic: Slack's DM header shows neither a status message nor the room's own topic.
    /// - The star, the bell, the facepile, Find, the details and all four tabs follow the membership: joined shows them
    ///   (the star and the bell where the account may tag rooms and set alerts); held keeps the facepile, Find, the
    ///   details and the tabs; an invite or a preview shows the name as plain text and the Messages tab only.
    /// - The bell rings while every message alerts (`alertingBell`), as Slack's header draws "All new posts".
    /// - The facepile's faces are the first three joined members, the user left out while three others exist, each with
    ///   their picture or named monogram; its count is the room's joined count and its requests the members asking to
    ///   join.
    /// - The call split button follows `call`, 3.29's placing fact (exactly two joined members, the power to send the
    ///   invite, `placeCall`), not the room's directness.
    package static func headerContent(
        name: String, room: RoomId, me: UserId, facts: ShownConversationFacts, capabilities: AccountCapabilities, call: CallToolbarItem,
        peer presence: PeerPresence? = nil, images: [MxcUri: CGImage] = [:], peerTrust: PersonTrust = .unverified,
        creation: CreatedConversationHeading? = nil, addressLabel: RoomListItem.AddressLabel? = nil, titleTail: String? = nil
    ) -> ConversationHeaderContent {
        let stored = facts.header
        let joinedMembers = stored?.joinedMembers ?? []
        let direct = directPeer(of: facts, me: me)
        let guest = capabilities.tokenAccess == .guest
        func face(_ member: StoredHeaderMember) -> AvatarContent {
            if let uri = member.avatar, let image = images[uri] {
                return .photo(image)
            }
            return .defaultAvatar(userID: member.user)
        }
        let kind: HeaderKind
        var kindPresence: PresenceMark?
        if let direct {
            kind = .person(face(direct))
            kindPresence = PresenceMark(guest ? .guestAccount : .person(presence?.state))
        } else if stored == nil, let peer = creation?.peer {
            kind = .person(.defaultAvatar(userID: peer))
        } else {
            kind = stored?.access == .publicRoom || (stored == nil && creation?.publicJoin == true) ? .publicRoom : .privateRoom
        }
        let star: HeaderStar
        let alerts: HeaderAlerts
        let present: Bool
        switch facts.menu {
        case .joined(let joined):
            present = true
            star = capabilities.availability(of: .tagRoom) == .offered ? (joined.tags.contains(.favourite) ? .on : .off) : .absent
            let mayAlert = capabilities.availability(of: .setRoomNotificationLevel) == .offered
            switch joined.alerts {
            case .read(.muted): alerts = mayAlert ? .hidden : .absent
            case .read(.alerting): alerts = mayAlert ? alertingBell(joined.notifications) : .absent
            case .loading: alerts = mayAlert ? .loading : .absent
            }
        case .held:
            present = true
            star = .absent
            alerts = .absent
        case .invited, .none:
            present = false
            star = .absent
            alerts = .absent
        }
        let members: HeaderMembers?
        if direct != nil || !present {
            members = nil
        } else if let stored {
            let faces = facepileMembers(of: stored, me: me).map { face(stored.profile(of: $0)) }
            members = HeaderMembers(faces: faces, count: stored.joinedCount, asked: stored.asked)
        } else {
            members = nil
        }
        let peer = joinedMembers.first { $0 != me }
        // The face of the member a call here rings from: the person of a one-to-one conversation, else the room's other
        // joined member (a call can ring in any room of two joined members).
        let peerFace = direct.map(face) ?? peer.flatMap { peer in stored.map { face($0.profile(of: peer)) } }
        let audience: String? = switch stored?.access {
        case .restricted?, .knockRestricted?, .knock?:
            stored.map { SettingsWords.joinRule($0.access, names: facts.accessNames) }
        case nil, .unrecognised?: creation?.audience
        default: nil
        }
        let listsPeople = if case .heroes(let names, _)? = facts.name { names.count > 1 } else { false }
        return ConversationHeaderContent(
            name: name, kind: kind, star: star, notEncrypted: stored?.encryption == .notEncrypted, members: members,
            alerts: alerts, tabs: present ? .all : .messagesOnly, conversation: room.rawValue, details: present ? .offered : .none, find: present,
            call: call, callPeer: direct != nil ? name : peer?.rawValue, callPeerFace: peerFace, kindPresence: kindPresence,
            verifiedPerson: peerTrust.isVerified ? direct.map { $0.name ?? $0.user.rawValue } : nil, encrypted: stored?.encryption == .encrypted,
            audience: direct == nil ? audience : nil, listsPeople: listsPeople, addressLabel: addressLabel, titleTail: titleTail)
    }

    /// The bell of a room whose alerts show, as Slack's header picks it for the level (3.13.4): the ringing bell where
    /// every message alerts, by the room's own rule or its default; the plain bell where only mentions and keywords do,
    /// and before the level is read.
    package static func alertingBell(_ state: RoomNotificationState?) -> HeaderAlerts {
        guard let state else {
            return .alerting
        }
        return DetailsPlan.notifications(state).level.ringsBell ? .ringing : .alerting
    }

    /// The facepile's members: the first three joined, the user left out while three others are joined.
    static func facepileMembers(of stored: StoredHeaderFacts, me: UserId) -> [UserId] {
        let others = stored.joinedMembers.filter { $0 != me }
        return others.count >= 3 ? Array(others.prefix(3)) : Array(stored.joinedMembers.prefix(3))
    }

    /// The person of a one-to-one conversation, the account itself in its own: the summary lists it as a direct chat and its other person is the
    /// store's sole other joined member, by the rule the details open by (the server's joined count while the member
    /// list is partly loaded), so the header and the details agree on a one-to-one conversation and a group.
    static func directPeer(of facts: ShownConversationFacts, me: UserId) -> StoredHeaderMember? {
        guard let peer = facts.face.person else {
            return nil
        }
        return facts.faceProfile ?? facts.header?.profile(of: peer) ?? StoredHeaderMember(user: peer, name: nil, avatar: nil)
    }

    /// The pictures the header draws for `facts`: the one-to-one person's, or the facepile's faces'.
    static func headerPictures(of facts: ShownConversationFacts, me: UserId) -> Set<MxcUri> {
        if let direct = directPeer(of: facts, me: me) {
            return Set([direct.avatar].compactMap(\.self))
        }
        guard let stored = facts.header else {
            return []
        }
        return Set(facepileMembers(of: stored, me: me).compactMap { stored.profile(of: $0).avatar })
    }

    /// Prefer the synced name and the sidebar. After a successful creation use
    /// the submitted label until the first sync supplies the actual room state.
    func conversationName(of room: RoomId, facts: ShownConversationFacts, in session: AccountSession) -> String {
        // The account's own conversation is named by the account, as its row is.
        if facts.face.person == session.surface.account.userId, let item = session.list.displayed.first(where: { $0.id == room }) {
            return RoomListText.title(item.title, locale: parts.locale)
        }
        if let name = facts.name {
            return RoomListText.title(RoomTitle(name, locale: parts.locale), locale: parts.locale)
        }
        if let item = session.list.displayed.first(where: { $0.id == room }) {
            return RoomListText.title(item.title, locale: parts.locale)
        }
        return session.creationHeading(for: room)?.name ?? L10n.roomTitleUnnamed()
    }

    /// Gives the header, the rail and the toolbar their actions: the header's menu is the Conversation menu's items
    /// ([D54], `headerMenuMatchesTheConversationMenu`), its title opens the details, its facepile their Members tab and its
    /// call segment the call; the rail's tabs choose the list's view and its tiles open their menus. The toolbar's search
    /// field is the search controller's (`configureSearch(for:)`).
    func configureShell() {
        shell.sidebarDivider.onTab = { [weak self] direction in self?.cycleRegions(direction) ?? .notHandled }
        for button in [header.star, header.find, toolbar.band.back, toolbar.band.forward, toolbar.band.help] {
            button.target = router
        }
        header.headerMenu = { [weak self] in
            self?.headerMenu()
        }
        header.notificationMenu = { [weak self] in
            self?.notificationLevelMenu()
        }
        header.callMenu = { [weak self] in
            self?.callMenu()
        }
        header.onDetails = { [weak self] in
            self?.showDetails()
        }
        header.onMembers = { [weak self] in
            self?.showDetailsMembers()
        }
        header.onCall = { [weak self] in
            self?.pressCall()
        }
        header.onJoinWithCamera = { [weak self] in
            self?.pressJoin(withCamera: true)
        }
        headerImages.delivered = { [weak self] in
            self?.refreshShell()
        }
        let rail = shell.rail
        rail.onTab = { [weak self] tab in
            self?.chooseRailTab(tab)
        }
        rail.onTabHover = { [weak self] tab, inside in
            self?.railTabHovered(tab, inside: inside)
        }
        rail.onAccountHover = { [weak self] inside in
            self?.railAccountHovered(inside: inside)
        }
        railPeek.content = { [weak self] target in
            switch target {
            case .tab(let tab): self?.railPeekContent(for: tab)
            case .space(let space): self?.railPeekContent(for: .home, space: space)
            case .unreads: self?.compactUnreadsList()
            case .account: self?.accountSwitcher()
            }
        }
        rail.accountMenu = { [weak self] in
            self?.railPeek.close()
            return self?.accountMenu()
        }
        rail.createMenu = { [weak self] in
            self?.createMenu()
        }
        rail.profileMenu = { [weak self] in
            self?.profileMenu()
        }
    }

    /// The header's ⋯ menu (3.7.2, 3.29.3), grouped as Slack's channel menu and drawn as its card without leading glyphs,
    /// in the row card's sentence case: Room details ⌥⌘I, Copy › (Copy link), Star room | Mark as read, Move to low
    /// priority, Tags › | Find in conversation ⌥⌘F, Jump to date… | Verify… | Leave room, Forget conversation… or
    /// Remove from list…, in `destructive`. Each item borrowed from the
    /// Conversation menu is shown exactly when that menu shows it, with its title, key, symbol and action, so its gate is
    /// the menu's; it adds only View › Show Details, titled Conversation Details… since it only opens (it opens what the
    /// header's title opens, and never closes the right card), and Edit › Find › Find in Conversation. Over an invite or a
    /// preview, where the header offers no details and no Find (3.7.1 item 4, 3.7.4), those two are hidden. Symbols
    /// show, as in the message menu.
    package func headerMenu() -> NSMenu? {
        guard let conversation = menuBar.menu(.conversation) else {
            return nil
        }
        menuBar.menuNeedsUpdate(conversation)
        let source = conversation.items
        let router = router
        func borrowed(_ action: FabricMenuAction) -> NSMenuItem? {
            guard let item = source.first(where: { $0.action == action.selector }) else {
                return nil
            }
            let copy = NSMenuItem(title: item.title, action: item.action, keyEquivalent: item.keyEquivalent)
            copy.keyEquivalentModifierMask = item.keyEquivalentModifierMask
            copy.isHidden = item.isHidden
            copy.image = item.image
            copy.tag = item.tag
            copy.representedObject = item.representedObject
            copy.target = router
            return copy
        }
        let offersDetails = Self.offersDetails(conversation: self.conversation)
        func own(_ title: String, _ action: Selector, target: AnyObject, _ command: ShortcutCommand, _ symbol: SymbolName) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            Self.applyShortcut(command, to: item)
            item.target = target
            item.isHidden = !offersDetails
            return item
        }
        var tags: NSMenuItem?
        if let holder = source.first(where: { $0.identifier == FabricMenuBar.tagsIdentifier }) {
            let copy = NSMenuItem(title: holder.title, action: nil, keyEquivalent: "")
            copy.submenu = shownTagsMenu(newTag: L10n.cardNewTag()) ?? (holder.submenu?.copy() as? NSMenu)
            copy.isHidden = holder.isHidden
            copy.image = holder.image
            tags = copy
        }
        let leaving = [FabricMenuAction.leaveConversation, .forgetConversation, .removeFromList].compactMap(borrowed)
        leaving.forEach { $0.drawsAsDestructive() }
        var copyHolder: NSMenuItem?
        if let link = borrowed(.copyConversationLink) {
            let holder = NSMenuItem(title: L10n.headerCopyMenu(), action: nil, keyEquivalent: "")
            holder.submenu = NSMenu()
            holder.submenu?.addItem(link)
            holder.isHidden = link.isHidden
            copyHolder = holder
        }
        let groups: [[NSMenuItem]] = [
            [
                own(L10n.headerConversationDetails(), #selector(MainWindowController.openConversationDetails(_:)), target: self, NavigationShortcuts.details, .infoCircle),
                copyHolder, borrowed(.togglePin),
            ].compactMap(\.self),
            [borrowed(.toggleRead), borrowed(.toggleLowPriority), tags].compactMap(\.self),
            [
                own(L10n.menuFindInConversation(), FabricMenuAction.findInConversation.selector, target: router, SearchCallFileShortcuts.findInConversation, .magnifyingglass),
                borrowed(.jumpToDate),
            ].compactMap(\.self),
            [borrowed(.verifyPerson)].compactMap(\.self),
            leaving,
        ]
        let menu = NSMenu()
        for group in groups where group.contains(where: { !$0.isHidden }) {
            if !menu.items.isEmpty {
                menu.addItem(.separator())
            }
            group.forEach(menu.addItem)
        }
        menu.items.forEach { $0.image = nil }
        retitleForCard(menu)
        return menu
    }

    /// The header card's items in the row card's sentence-case words, the menu bar's Title Case words replaced.
    private func retitleForCard(_ menu: NSMenu) {
        let direct = session.map { session in session.list.displayed.first { $0.id == session.shownRoom }?.face != .room } ?? false
        let words: [String: String] = [
            L10n.headerConversationDetails(): direct ? L10n.sidebarMenuConversationDetails() : L10n.sidebarMenuRoomDetails(),
            L10n.menuCopyConversationLink(): L10n.sidebarMenuCopyLink(),
            L10n.menuPin(): direct ? L10n.sidebarMenuStarConversation() : L10n.sidebarMenuStarRoom(),
            L10n.menuUnpin(): direct ? L10n.sidebarMenuUnstarConversation() : L10n.sidebarMenuUnstarRoom(),
            L10n.menuMarkAsRead(): L10n.cardMarkAsRead(), L10n.menuMarkAsUnread(): L10n.cardMarkAsUnread(),
            L10n.menuMoveToLowPriority(): L10n.cardMoveToLowPriority(), L10n.menuRemoveFromLowPriority(): L10n.cardRemoveFromLowPriority(),
            L10n.menuFindInConversation(): L10n.cardFindInConversation(), L10n.menuJumpToDate(): L10n.cardJumpToDate(),
            L10n.menuLeaveConversation(): direct ? L10n.sidebarMenuLeaveConversation() : L10n.sidebarMenuLeaveRoom(),
            L10n.menuForgetConversation(): L10n.cardForgetConversation(), L10n.menuRemoveFromList(): L10n.cardRemoveFromList(),
        ]
        // The Tags submenu holds the account's own tag names, which are left as they are.
        for item in menu.items + (menu.items.first { $0.title == L10n.headerCopyMenu() }?.submenu?.items ?? []) {
            guard let word = words[item.title] else { continue }
            // A destructive item draws its attributed title, so that takes the new words in its own ink.
            let styled = item.attributedTitle.flatMap { $0.length > 0 ? NSMutableAttributedString(attributedString: $0) : nil }
            item.title = word
            if let styled {
                styled.replaceCharacters(in: NSRange(location: 0, length: styled.length), with: word)
                item.attributedTitle = styled
            }
        }
    }

    /// The header call chevron's menu (3.25.1): Video Call, Voice Call, a separator and Share My Screen…, sending the
    /// Conversation menu's call actions, so each item is enabled exactly when its menu-bar item is.
    package func callMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: L10n.headerVideoCall(), action: FabricMenuAction.startVideoCall.selector, keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: L10n.headerVoiceCall(), action: FabricMenuAction.startVoiceCall.selector, keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L10n.menuShareMyScreen(), action: FabricMenuAction.shareMyScreen.selector, keyEquivalent: ""))
        return menu
    }

    /// The rail's Create menu (3.3.4), as Slack's (the reference Slack, 2026-12-05): a Create heading over Message, Group
    /// or room and Space, each a round tile with a line under its title, then a separator and Browse public rooms. Each
    /// row sends its File menu item's action (New Message, New Group or Room…, Create Space…, Browse Public Rooms…) with
    /// its keys and visibility, so it is enabled and gated as that item is; Browse public rooms is checked while the
    /// directory it opened shows.
    package func createMenu() -> NSMenu {
        let menu = NSMenu()
        menu.identifier = MenuCard.tiles
        menu.addItem(MenuCard.headingItem(L10n.createMenuHeading()))
        let rows: [(action: FabricMenuAction, title: String, line: String?, tile: MenuCardTile, glyph: NSImage)] = [
            (.newMessage, L10n.createMenuMessage(), L10n.createMenuMessageLine(), .message, SlackGlyph.compose.image(label: "")),
            (.newGroupOrRoom, L10n.createMenuRoom(), L10n.createMenuRoomLine(), .room, SlackGlyph.hash.image(label: "")),
            (.createSpace, L10n.createMenuSpace(), L10n.createMenuSpaceLine(), .space, CreateMenuSymbols.image(.grid)),
            (.browsePublicRooms, L10n.createMenuBrowse(), nil, .plain, CreateMenuSymbols.image(.globe)),
        ]
        for row in rows {
            guard let source = fileMenuSource(row.action) else {
                continue
            }
            let item = MenuCardTileItem(title: row.title, action: row.action.selector, keyEquivalent: source.keyEquivalent)
            item.keyEquivalentModifierMask = source.keyEquivalentModifierMask
            item.isHidden = source.isHidden
            item.subtitle = row.line
            item.tile = row.tile
            item.image = row.glyph
            if row.action == .browsePublicRooms {
                menu.addItem(.separator())
                item.state = roomBrowser?.fromDirectory == true ? .on : .off
            }
            menu.addItem(item)
        }
        return menu
    }

    /// The File menu's item for `action`; nil where the File menu has none.
    func fileMenuSource(_ action: FabricMenuAction) -> NSMenuItem? {
        menuBar.menu(.file)?.items.first { $0.action == action.selector }
    }

    /// A copy of the File menu's item for `action`, with its title, keys and visibility and its action sent through the
    /// responder chain, so the copy is enabled and gated as the File item is, and a symbol for it; nil where the File
    /// menu has no such item.
    func fileMenuItem(_ action: FabricMenuAction) -> NSMenuItem? {
        guard let source = fileMenuSource(action) else {
            return nil
        }
        let symbols: [FabricMenuAction: SymbolName] = [
            .newMessage: .squareAndPencil, .newGroupOrRoom: .person2, .createSpace: .squareGrid2x2, .browsePublicRooms: .globe,
        ]
        let item = NSMenuItem(title: source.title, action: action.selector, keyEquivalent: source.keyEquivalent)
        item.keyEquivalentModifierMask = source.keyEquivalentModifierMask
        item.isHidden = source.isHidden
        item.image = symbols[action].map { FabricSymbol.image(SymbolUse($0, 13.5)) } ?? nil
        return item
    }

    /// Supplies View's Account submenu only while there is a choice of signed-in accounts.
    package func menuBarAccounts() -> NSMenu? {
        signedInAccounts.count >= 2 ? accountMenu(switchingOnly: true) : nil
    }

    /// The account tile's menu (3.19), grouped as Slack's workspace menu: the server's tile, name and address; Preferences
    /// ⌘,; then one item per signed-in account in Settings > Accounts' order, its display name as title and the user ID
    /// as subtitle (" · Guest" after it for a guest), a checkmark on the window's account; an account whose display name
    /// is not known (no stored member event names it, or its session is not open yet) is titled with its user ID and has
    /// no subtitle but " Guest" for a guest, so no item names the user ID twice. An account whose Dock badge value is
    /// above 0 shows it as the item's badge. Choosing another switches the window. Then Add account… and Sign out….
    package func accountMenu(switchingOnly: Bool = false) -> NSMenu {
        let menu = NSMenu()
        menu.identifier = Self.accountMenuIdentifier
        if !switchingOnly, let session {
            let server = session.surface.account.userId.server.rawValue
            let head = NSMenuItem(title: server, action: nil, keyEquivalent: "")
            head.identifier = MenuCard.workspace
            head.isEnabled = false
            head.image = SpaceTileInitials.image(name: server, roomID: server, locale: parts.locale, side: MenuCard.personAvatar)
            head.subtitle = signedInAccounts.first { $0.key == session.surface.key }.map { Self.serverAddress($0.homeserver.url) } ?? server
            menu.addItem(head)
            menu.addItem(.separator())
            // Slack's Preferences with its keys, the window's Settings command.
            let settings = NSMenuItem(title: L10n.menuPreferences(), action: FabricMenuAction.openSettings.selector, keyEquivalent: "")
            Self.applyShortcut(WindowShortcuts.settings, to: settings)
            menu.addItem(settings)
            menu.addItem(.separator())
        }
        accountItems().forEach(menu.addItem)
        if switchingOnly { return menu }
        accountActions().forEach(menu.addItem)
        if signOutItem() == nil {
            let settings = NSMenuItem(title: L10n.menuPreferences(), action: FabricMenuAction.openSettings.selector, keyEquivalent: "")
            Self.applyShortcut(WindowShortcuts.settings, to: settings)
            menu.addItem(settings)
        }
        return menu
    }

    /// One item per signed-in account, in Settings > Accounts' order, as `accountMenu` describes them; choosing another
    /// switches the window.
    package func accountItems() -> [NSMenuItem] {
        let shown = session?.surface.key ?? storePageAccount
        let opened = openedSessions()
        let users = signedInAccounts.map(\.userId)
        return signedInAccounts.enumerated().map { index, row in
            let user = row.userId.rawValue
            let accountSession = opened.first { $0.surface.key == row.key }
            let name = accountSession?.ownName.map(MenuText.name)
            let item = AccountPhotoMenuItem(title: name ?? user, action: #selector(MainWindowController.switchAccount(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = row.key.rawValue
            let subtitle = Self.accountSubtitle(user: user, named: name != nil, guest: row.access == .guest)
            let session = AccountCaption.sessionLabel(at: index, among: users)
            item.subtitle = session.map { label in subtitle.map { "\($0) · \(label)" } ?? label } ?? subtitle
            item.state = row.key == shown ? .on : .off
            item.show(person: row.userId, photo: accountSession?.ownPhoto, from: accountSession?.avatars, side: 28)
            item.badge = Self.accountBadge(accountBadges[row.key] ?? .hidden)
            return item
        }
    }

    /// Add account… and Sign out… under the accounts, as Slack's workspace menu ends wherever it opens.
    package func accountActions() -> [NSMenuItem] {
        let add = NSMenuItem(title: L10n.cardAddAccount(), action: #selector(MainWindowController.addAccountFromMenu(_:)), keyEquivalent: "")
        add.target = self
        Self.applyShortcut(NavigationShortcuts.addAccount, to: add)
        return [add] + [signOutItem()].compactMap(\.self)
    }

    /// The workspace head's address under the server's name: the homeserver's host, with its port when it has one.
    static func serverAddress(_ url: URL) -> String {
        guard let host = url.host() else {
            return url.absoluteString
        }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    /// An account item's badge for its Dock badge value: the count, "99+" past 99, the dot for unread activity, none
    /// when all is read.
    static func accountBadge(_ value: BadgeValue) -> NSMenuItemBadge? {
        switch value {
        case .hidden: nil
        case .count(let count): NSMenuItemBadge(count: count)
        case .overflow, .activity: NSMenuItemBadge(string: value.label)
        }
    }

    /// An account item's subtitle: the user ID under a display name, " · Guest" after it for a guest; under the user ID
    /// itself, nothing, or "Guest" for a guest.
    package static func accountSubtitle(user: String, named: Bool, guest: Bool) -> String? {
        switch (named, guest) {
        case (true, false): user
        case (true, true): L10n.accountMenuGuestSubtitle(user: user)
        case (false, false): nil
        case (false, true): L10n.accountMenuGuest()
        }
    }

    /// Shows `session`'s account on the rail: its name, and its own photo as its profile names it once the picture is
    /// decoded (its monogram until then, and while the profile has none), as the person's other clients show it.
    func showOwnAccount(of session: AccountSession) {
        let user = session.surface.account.userId
        followOwnPhoto(of: session)
        shell.rail.show(
            account: RailAccount(user: user.rawValue, server: user.server.rawValue, displayName: session.ownName.map(MenuText.name), locale: parts.locale),
            photo: ownPhotos[session.surface.key]?.image)
    }

    /// Asks for `session`'s own photo as its profile last named it, once per photo: a new photo (set here or on another
    /// device) releases the old picture and asks for the new one; a profile with none shows the monogram. Each picture
    /// that arrives draws the rail again while the window shows the account.
    private func followOwnPhoto(of session: AccountSession) {
        let key = session.surface.key
        let uri = session.ownPhoto
        guard ownPhotos[key]?.uri != uri else {
            return
        }
        ownPhotos.removeValue(forKey: key)?.picture.cancel()
        guard let uri else {
            return
        }
        let picture = PersonPicture()
        ownPhotos[key] = OwnPhotoShown(uri: uri, picture: picture)
        picture.changed = { [weak self, weak session] state in
            guard let self, self.ownPhotos[key]?.uri == uri, case .photo = state else {
                return
            }
            self.statistics.ownPhotosShown += 1
            if let session, self.session === session {
                self.showOwnAccount(of: session)
            }
        }
        let pixels = Int((OwnPhotoShown.side * (window?.backingScaleFactor ?? 2)).rounded(.up))
        picture.observe(session.surface.account.userId, photo: uri, from: session.profilePhotos, pixels: pixels)
    }

    /// An account menu item was chosen: the window shows that account, its list, scope and conversation as it left
    /// them, with the right card closed (no history entry, 3.19); an account whose store cannot be opened shows its
    /// store page [S31], from which the tile still switches. An account that left before the menu heard it, or one the
    /// registry cannot be read for now, is refused and said, the window staying as it was; a refused choice is no switch.
    @objc func switchAccount(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let row = signedInAccounts.first(where: { $0.key.rawValue == raw }) else {
            return
        }
        switchToAccount(row.key)
    }

    /// Switches through the same account-opening path as a choice in the account menu.
    func switchToAccount(_ key: AccountKey) {
        guard let row = signedInAccounts.first(where: { $0.key == key }) else { return }
        if key != session?.surface.key {
            keepPagePlace()
            saveHistoryPlace()
        }
        // Choosing the shown account is a choice too: a switch to another account still waiting for its session lands
        // nowhere after it.
        let ticket = startNavigation()
        guard row.key != session?.surface.key else {
            return
        }
        let opener = openAccount
        beginAccountSwitchCover()
        // The registry check can span several key events. Start protecting the
        // outgoing draft in the same turn as the account choice.
        let window = self.window as? ShellWindow
        let last = histories[key]?.current
        let target = last.flatMap { entry -> TimelineKey? in
            guard entry.isRoomVisit else { return nil }
            return entry.threadPlace?.replyDraft ?? TimelineKey(account: key, room: entry.room, thread: .main)
        }
        window?.returningComposer = ReturningComposer(switchingTo: target, navigation: ticket, from: pane.composer?.textView)
        tasks.spawn { [weak self, weak window] in
            let opened: AccountSession
            let opening = await opener(row.key)
            var page: ReadingReturn?
            var draft: DraftKeeper.Opening?
            if case .opened(let session) = opening, let last, last.isRoomVisit, session.shownRoom != nil {
                // Give an invalidated listing the same local read time as the
                // parent transcript. Opening checks again for later changes.
                let files = last.target.tab == .files && session.heldFiles?.room == last.room ? session.heldFiles : nil
                files?.refreshPreparation()
                page = await self?.prepareReadingReturn(to: last, in: session, navigation: ticket)
                if let files, page != nil, self?.isLatestNavigation(ticket) == true {
                    _ = await session.readHeader(for: last.room)
                    await files.finishPreparation()
                }
                if let page, case .room(_, _, let previous) = session.shown, previous.draftKey == page.place.timeline,
                   !previous.textView.string.isEmpty || !previous.attachments.isEmpty {
                    draft = await self?.draftKeeper?.opening(for: page.place.timeline)
                }
            }
            let pending = window?.returningComposer.flatMap { $0.navigation == ticket ? $0 : nil }
            if pending != nil { window?.returningComposer = nil }
            guard self?.isLatestNavigation(ticket) != false else {
                return
            }
            self?.endAccountSwitchCover()
            switch opening {
            case .opened(let session):
                opened = session
            case .notSignedIn:
                self?.refuseSignedOut(row.key)
                return
            case .accountsUnreadable:
                self?.refuseUnreadableAccounts()
                return
            case .busy:
                Log.ui.notice("the account chosen in the account menu is held by another process; the window says it is opening")
                self?.showStoreBusy(of: row.key)
                self?.statistics.accountSwitches += 1
                return
            case .unreadable:
                Log.ui.notice("the account chosen in the account menu could not be opened")
                self?.showStorePage(of: row.key)
                self?.statistics.accountSwitches += 1
                return
            }
            guard let self, opened.ui.isLive else {
                self?.refuseSignedOut(row.key)
                return
            }
            self.split.showRightCard(false)
            self.statistics.accountSwitches += 1
            if let page, self.isSignedIn(key), self.lockedSlots.state == .active {
                guard self.show(session: opened, restoring: false) else { return }
                self.stepping = page.entry
                self.selectTabOnArrival(of: page.entry)
                window?.returningComposer = pending
                self.resumeReading(page, navigation: ticket)
                if let draft { self.pane.composer?.restorePreparedDraft(draft) }
                return
            }
            self.show(session: opened)
            if let pending, let window, self.session === opened, self.lockedSlots.state == .active, !window.isUnderSheet,
               let target, let composer = self.pane.composer, composer.draftKey == target {
                self.focus.roomOpened(target.room)
                window.returningComposer = pending
                pending.resume(in: window, composer: composer)
            }
        }
    }

    /// Covers the sidebar and the conversation with their skeletons once the loading delay passes while another account
    /// opens (C-134); a switch answered sooner shows nothing in between.
    private func beginAccountSwitchCover() {
        endAccountSwitchCover()
        let cover = AccountSwitchCover(
            sidebar: (sidebar.view, sidebar.body), pane: (pane.view, pane.body), contrast: shell.options.options.contrast)
        accountSwitchCover = cover
        let clock = OpenedClock.continuous(of: parts.time)
        accountSwitchCoverDelay = tasks.spawnCancellable { [weak self, weak cover] in
            do {
                try await clock.sleep(for: MotionToken.loadingDelay.duration)
            } catch {
                return
            }
            guard let self, let cover, accountSwitchCover === cover, storePage == nil else {
                return
            }
            cover.show()
        }
    }

    /// Ends the switch's cover, whatever the switch's answer, or when the person goes elsewhere first.
    func endAccountSwitchCover() {
        accountSwitchCoverDelay?.cancel()
        accountSwitchCoverDelay = nil
        accountSwitchCover?.end()
        accountSwitchCover = nil
    }

    /// Add Account…: the sign-in window for another account (3.19, [S22]), as Settings' Add Account… row opens it.
    @objc package func addAccountFromMenu(_ sender: Any?) {
        processParts?.addAccount()
    }

    /// The account menu's and the profile menu's Settings…: Settings on the shown account's row, on the tab it showed
    /// last (3.24, the account rows replace revision 2's Accounts pane); Notifications while no account is shown.
    @objc package func openAccountsSettings(_ sender: Any?) {
        openShownAccountSettings()
    }

    /// The profile menu's Update your status, ⇧⌘Y and a profile's Set a status: Slack's Set a status dialog over the
    /// window for the shown account, its Save writing the status as Settings' Status field does; a guest, who has no
    /// status, gets Account Information, and no account Notifications.
    @objc package func openStatusSettings(_ sender: Any?) {
        guard let session else {
            openSettings(.notifications)
            return
        }
        guard session.capabilities.current.tokenAccess != .guest else {
            openSettings(.account(session.surface.key, tab: .accountInformation))
            return
        }
        let presence = session.settings.presence
        let controller = FormHosting.setStatus(
            current: presence.statusMessage ?? "", enabled: presence.showOnline == .shown, formatting: parts.formatting,
            save: { [weak self, weak presence] text in
                guard let presence, await presence.setStatus(text) == .recorded else {
                    return false
                }
                self?.closeStatusSheet()
                return true
            },
            cancel: { [weak self] in self?.closeStatusSheet() })
        present(.setStatus, titled: L10n.statusSheetTitle(), in: session.ui, controller: controller)
    }

    /// Closes the Set a status dialog, if it is the form shown.
    private func closeStatusSheet() {
        if case .setStatus? = form?.kind {
            closeForm()
        }
    }

    /// The profile menu's Sign Out… and Remove Guest Account…: the shown account's Account Information, whose
    /// account-ending group starts the departure (3.3.4, 3.24.2).
    @objc package func openDepartureSettings(_ sender: Any?) {
        guard let account = session?.surface.key else {
            openSettings(.notifications)
            return
        }
        openSettings(.account(account, tab: .accountInformation))
    }

    /// The own avatar's profile menu (3.3.4), in Slack's words: a disabled header with the display name (or the user ID),
    /// the presence line and the user ID; Update your status (full accounts only: a guest has no Status field, 3.24.1),
    /// Set yourself as away or active (sending what the Settings checkbox sends), a separator, Profile, Preferences ⌘,,
    /// a separator, and Sign out… (Remove guest account… for a guest), which opens Settings > Accounts, where 3.24's
    /// departure flow starts.
    package func profileMenu() -> NSMenu {
        let menu = NSMenu()
        guard let session else {
            let settings = NSMenuItem(title: L10n.menuSettings(), action: FabricMenuAction.openSettings.selector, keyEquivalent: "")
            Self.applyShortcut(WindowShortcuts.settings, to: settings)
            menu.addItem(settings)
            return menu
        }
        let user = session.surface.account.userId.rawValue
        let presence = Self.profilePresence(session.settings.presence.showOnline)
        let name = session.ownName.map(MenuText.name)
        let head = AccountPhotoMenuItem(title: name ?? user, action: nil, keyEquivalent: "")
        // Slack's presence line straight under the name; the Matrix ID follows.
        let lines = [presence.line, name == nil ? nil : user].compactMap(\.self)
        head.subtitle = lines.isEmpty ? nil : lines.joined(separator: "\n")
        head.isEnabled = false
        // Slack's account header, every line of it shown (A67: one line cut the presence line off).
        head.identifier = MenuCard.person
        if presence.isKnown {
            head.representedObject = presence.checked ? AppKitMenuCardSurface.Presence.active : AppKitMenuCardSurface.Presence.away
        }
        head.show(person: session.surface.account.userId, photo: session.ownPhoto, from: session.avatars, side: MenuCard.personAvatar)
        menu.addItem(head)
        let guest = session.capabilities.current.tokenAccess == .guest
        if !guest, presence.offered {
            // Keep the edit action audible when the current status replaces the field's placeholder.
            let prompt = L10n.profileMenuUpdateStatus()
            let message = session.settings.presence.statusMessage?.split(whereSeparator: \.isNewline).joined(separator: " ") ?? ""
            let status = NSMenuItem(
                title: message.isEmpty ? prompt : message, action: #selector(MainWindowController.openStatusSettings(_:)), keyEquivalent: "")
            if !message.isEmpty { status.setAccessibilityLabel(prompt + ", " + message) }
            status.target = self
            status.identifier = MenuCard.statusField
            menu.addItem(status)
        }
        if presence.offered {
            // Slack's sentence for the toggle, naming what it does rather than checking a state.
            let show = NSMenuItem(
                title: presence.checked ? L10n.profileMenuSetAway() : L10n.profileMenuSetActive(),
                action: presence.isKnown ? #selector(MainWindowController.toggleShowOnline(_:)) : nil, keyEquivalent: "")
            show.target = self
            show.representedObject = !presence.checked
            show.cardEmphasis = presence.checked ? L10n.profileMenuAwayWord() : L10n.profileMenuActiveWord()
            show.isEnabled = presence.isKnown
            Self.applyShortcut(NavigationShortcuts.onlineVisibility, to: show)
            menu.addItem(show)
            // Slack's presence group ends here, its Profile group follows.
            menu.addItem(.separator())
        }
        let profile = NSMenuItem(title: L10n.cardViewProfile(), action: #selector(MainWindowController.viewOwnProfile(_:)), keyEquivalent: "")
        profile.target = self
        Self.applyShortcut(NavigationShortcuts.ownProfile, to: profile)
        menu.addItem(profile)
        // Slack's Preferences with its keys, the window's Settings command.
        let settings = NSMenuItem(title: L10n.menuPreferences(), action: FabricMenuAction.openSettings.selector, keyEquivalent: "")
        Self.applyShortcut(WindowShortcuts.settings, to: settings)
        menu.addItem(settings)
        menu.addItem(.separator())
        if let leave = signOutItem() {
            menu.addItem(leave)
        }
        return menu
    }

    /// Sign out… (Remove guest account… for a guest), opening the account's page where departure starts; nil without one.
    func signOutItem() -> NSMenuItem? {
        guard let session else {
            return nil
        }
        let guest = session.capabilities.current.tokenAccess == .guest
        let title = guest ? L10n.cardRemoveGuestAccount() : L10n.cardSignOut()
        let leave = NSMenuItem(title: title, action: #selector(MainWindowController.openDepartureSettings(_:)), keyEquivalent: "")
        leave.target = self
        Self.applyShortcut(NavigationShortcuts.signOut, to: leave)
        return leave
    }

    /// Copies a command's current key into a contextual menu item when the menu opens.
    static func applyShortcut(_ command: ShortcutCommand, to item: NSMenuItem) {
        let key = ShortcutBindings.shared.keys(for: command).first { !$0.modifiers.isEmpty }
        item.keyEquivalent = key?.key ?? ""
        item.keyEquivalentModifierMask = key?.modifiers.mask ?? []
    }

    /// What the profile menu shows of the Show When I'm Online choice as last read: shown is a green dot and "Active",
    /// hidden "Away"; a choice not read yet or unreadable claims neither, and its item is disabled (a
    /// fact not yet known, 3.29.2) and unchecked, an unreadable one saying so in the presence line in Settings' words
    /// (C-287). On a server that has presence switched off the menu has no presence line, no Status… and no Show When
    /// I'm Online.
    package static func profilePresence(_ visibility: OnlineVisibility) -> ProfileMenuPresence {
        switch visibility {
        case .shown: ProfileMenuPresence(line: L10n.profileMenuActive(), checked: true, isKnown: true)
        case .hidden: ProfileMenuPresence(line: L10n.profileMenuAway(), checked: false, isKnown: true)
        case .notRead: ProfileMenuPresence(line: nil, checked: false, isKnown: false)
        case .unreadable: ProfileMenuPresence(line: AccountFormCopy.presenceUnreadable, checked: false, isKnown: false)
        case .notKeptByServer: ProfileMenuPresence(line: nil, checked: false, isKnown: false, offered: false)
        }
    }

    /// Show When I'm Online takes the choice the menu's row offers, or flips the current reading for a keyboard shortcut.
    @objc func toggleShowOnline(_ sender: Any?) {
        guard let session else { return }
        let presence = session.settings.presence
        let show: Bool
        if let item = sender as? NSMenuItem, let wanted = item.representedObject as? Bool {
            show = wanted
        } else {
            let reading = Self.profilePresence(presence.showOnline)
            guard reading.isKnown else { return }
            show = !reading.checked
        }
        let ui = session.ui
        tasks.spawn { [weak self] in
            if case .notRecorded(let failure) = await presence.setShowOnline(show) {
                PressRecording.refused(.showOnline, failure, inform: { ui.inform($0, on: self?.window) })
            }
        }
    }

    /// View Profile: the user's own profile in the right card.
    @objc func viewOwnProfile(_ sender: Any?) {
        guard let session else {
            return
        }
        showProfile(session.surface.account.userId, of: session.surface.key)
    }

    /// Shows the account's presence on the rail's own avatar and follows the Show When I'm Online choice (3.3.4), which
    /// the session reads once the first frame is drawn. A guest receives no presence and shows none.
    private func followOwnPresence(of session: AccountSession) {
        guard session.capabilities.current.tokenAccess != .guest else {
            shell.rail.showOwnPresence(nil)
            return
        }
        session.ownPresenceChanged = { [weak self, weak session] in
            guard let self, let session, self.session === session else {
                return
            }
            self.shell.rail.showOwnPresence(Self.ownPresence(of: session))
        }
        shell.rail.showOwnPresence(Self.ownPresence(of: session))
    }

    /// The own avatar's presence mark for `session`.
    static func ownPresence(of session: AccountSession) -> PresenceMark? {
        let me = session.surface.account.userId
        let said = session.surface.ephemeral.snapshot().presence[me]?.state.map(PresenceState.init(wireValue:))
        return ownPresence(showOnline: session.showOnline, said: said)
    }

    /// The own avatar's presence mark: what the server last `said` of the account, or online while it said nothing (the
    /// app runs), shown only while the account shows its presence; a choice not read yet or unreadable shows none.
    package static func ownPresence(showOnline: OnlineVisibility, said: PresenceState?) -> PresenceMark? {
        let sharing: PresenceSharing
        switch showOnline {
        case .shown: sharing = .shown
        case .hidden, .notRead, .unreadable, .notKeptByServer: sharing = .hidden
        }
        return PresenceMark(.ownAccount(said ?? .online, sharing))
    }

    /// Shows `session`'s account on the rail, its spaces in the rail's space region, and the tabs and the locked state
    /// the session reads.
    func showRail(of session: AccountSession) {
        showOwnAccount(of: session)
        session.ownNameChanged = { [weak self, weak session] in
            guard let self, let session, self.session === session else {
                return
            }
            self.showOwnAccount(of: session)
        }
        followOwnPresence(of: session)
        let spaces = session.rail
        spaces.choose = { [weak self, weak session] scope in
            guard let self, let session, self.session === session else { return }
            // Clicking the active space normally clears it. With no sidebar
            // that same tile is how to reach another room in the space.
            let space = if case .space(let id) = scope { Optional(id) } else { session.railSelection.space }
            if let space, self.browseCompactList(.space(space)) { return }
            session.chooseScope(scope)
        }
        shell.rail.showSpaces(spaces)
        shell.rail.hasSpaces = spaces.showsRegion
        spaces.spacesChanged = { [weak self] any in
            self?.shell.rail.hasSpaces = any
        }
        applyActivityBadge(spaces.activityBadge)
        spaces.activityBadgeChanged = { [weak self, weak session] count in
            guard let self, let session, self.session === session else {
                return
            }
            self.applyActivityBadge(count)
        }
        spaces.spaceMenu = { [weak self] space in
            self?.spaceMenu(of: space)
        }
        session.filterChanged = { [weak self, weak session] in
            guard let self, let session, self.session === session else {
                return
            }
            self.followListScope()
        }
        session.list.waitForHome = { [weak self, weak session] items in
            guard let self, let session, self.session === session, lockedSlots.state == .active else { return false }
            return session.returnHomeIfNeeded(in: items)
        }
        session.list.presentScope = { [weak self, weak session] _, apply in
            guard let self, let session, self.session === session, session.listView.tab != .mentions else {
                apply()
                return
            }
            self.timeline.changingPane {
                let direct = session.listView.tab == .directMessages
                if direct || session.list.scope == .directMessages {
                    // Move the divider while neither set of rows needs to wrap at the other width.
                    self.showActivityFeed(false)
                    self.split.showDirectMessagesLayout(direct)
                }
                session.list.prepareScopePalette(self.currentSidebarPalette)
                apply()
                self.followListScope()
            }
        }
        followListScope()
    }

    /// The signed-in accounts changed: the title and the search placeholder name the shown account by the new list.
    func followSignedInAccounts() {
        if let session {
            nameSearchField(for: session)
        }
        refreshShell()
    }

    /// The window's title for `title` while it shows `account` (3.19): with two or more signed-in accounts it adds the
    /// account's user ID ("design-review – @noor:example.org"), for the Window menu and Mission Control.
    package static func windowTitle(_ title: String, of account: AccountKey, among accounts: [RegisteredAccount]) -> String {
        guard accounts.count >= 2, let address = accountAddress(of: account, among: accounts) else {
            return title
        }
        return "\(title) – \(address)"
    }

    /// A repeated Matrix ID needs the same session label as the account picker.
    static func accountAddress(of account: AccountKey, among accounts: [RegisteredAccount]) -> String? {
        guard let index = accounts.firstIndex(where: { $0.key == account }) else { return nil }
        let user = accounts[index].userId.rawValue
        let session = AccountCaption.sessionLabel(at: index, among: accounts.map(\.userId))
        return session.map { "\(user) · \($0)" } ?? user
    }

    /// The rail lights the tiles of what the window shows (3.5.1, C31): the session's `railSelection`, its tab, and the
    /// space the Home view shows ringed under a lit Home, as Slack keeps Home lit in every workspace.
    ///
    /// A press selects its rail destination immediately. The sidebar applies the destination's page and width together
    /// once it has the rows, then restores that scope's conversation.
    func followListScope() {
        // A read started before the lock can still finish. Unlock applies the latest scope.
        guard !shell.rail.isLocked else { return }
        guard let session else {
            followSidebarPalette()
            shell.rail.choose(.home)
            return
        }
        let selection = session.railSelection
        shell.rail.choose(selection.tab)
        session.rail.mark(selection.space)
        let mentions = selection.tab == .mentions
        guard mentions || session.listView.showsUnreads || !Self.awaitsRows(of: session) else {
            return
        }
        if activitySourceShown, session.returnHomeIfNeeded(in: session.list.displayed) { return }
        timeline.changingPane {
            if selection.tab == .directMessages, roomBrowser?.page.isDestination == true {
                closeRoomBrowser()
                // A DM already mounted under the page won't be opened again.
                if let room = session.shownRoom, session.list.displayed.contains(where: { $0.id == room }) {
                    var direct = HistoryEntry(account: session.surface.key, room: room)
                    direct.sidebar = .people
                    visit(direct)
                    refreshNavigation()
                }
            }
            if mentions {
                showActivityFeed(true)
            } else if session.listView.showsUnreads {
                showUnreadsList()
            } else {
                if unreadsList != nil {
                    if pane.tabContent is UnreadsListViewController { pane.showStatus(AppCopy.noRoomSelected) }
                    session.sidebar.showReplacement(nil)
                    if let window { focus.register(session.list.table, as: .roomList, in: window) }
                    session.updateFirstConversationCard()
                }
                showActivityFeed(false)
            }
            followSidebarPalette()
            if session.takeScopeChange() {
                session.restoreRailConversation()
                // Directories keeps to the space shown, as Slack's Browse and People keep to the workspace.
                session.directoryPage?.readJoinedRooms()
            }
        }
    }

    /// Whether `session`'s list still shows the rows of another view than the one chosen (Home's for DMs, the DMs'
    /// for Home, another space's) while the read of the chosen one runs; a read that failed is shown at once, with its
    /// notice, never waited on.
    package static func awaitsRows(of session: AccountSession) -> Bool {
        switch session.listModel.content {
        case .failed, .failedKeeping: return false
        case .loading, .loaded: break
        }
        return !session.list.scope.matches(session.listModel.filter)
    }

    /// Only the actual Direct Messages destination gets the Direct Messages sidebar palette (neutral in light mode).
    private var currentSidebarPalette: SidebarPalette {
        session?.listView.tab == .directMessages
            ? .directMessages(contrast: shell.options.options.contrast) : .workspace
    }

    func followSidebarPalette() {
        let palette = currentSidebarPalette
        shell.listPane.wash.sidebarPalette = palette
        session?.list.sidebarPalette = palette
        windowHealth.refreshSidebarPalette()
        if session?.listView.tab != .mentions {
            split.showDirectMessagesLayout(session?.listView.tab == .directMessages)
        }
        followBesideClose()
    }

    /// The window's account is locked or active again ([S20], CR-W14-25): the locked stand-ins, and the shell's actions
    /// the lock disables (the search field, Back and Forward, the rail's tabs, space tiles and +). `WindowHealth` calls it
    /// from the restriction board's fact, the one source of the lock: the session's presentation can show another state
    /// over the lock (credentials that need the user), and the lock still holds then.
    func applyLock(_ locked: LockedAccountState) {
        lockedSlots.apply(locked)
        let isLocked = locked == .locked
        toolbar.isLocked = isLocked
        shell.rail.isLocked = isLocked
        session?.rail.isEnabled = !isLocked
        // No view and no space is chosen while the lock hides the list (3.20.6); the list's view and its space come back
        // with it.
        if isLocked {
            railPeek.close()
            session?.heldFiles = nil
            preparedTabs = nil
            previousTabs = nil
            discardPreparedThreads()
            lockActivityInbox()
            closeRoomBrowser()
            shell.rail.choose(nil)
            session?.rail.mark(nil)
        } else {
            followListScope()
        }
    }

    /// A rail tab was clicked: it chooses the list's view as its View menu item does. The Home tab gives back the scope Home had
    /// (3.5.6), while View › Home goes to the whole account (3.5.1), so the tab does not go through the menu's action.
    func chooseRailTab(_ tab: RailTab) {
        guard let session, session.ui.isLive, lockedSlots.state == .active else {
            parts.sounds.play(.beep)
            return
        }
        if browseCompactList(.tab(tab)) { return }
        railPeek.close()
        switch tab {
        case .home, .directMessages: chooseConversationList(tab)
        case .mentions: perform(.activityInbox)
        }
        focusListAfterRailTab()
    }

    /// Return to a discussion through the same path as Back. A room ID
    /// alone cannot say whether the next word is for the room or its thread.
    func chooseConversationList(_ tab: RailTab, wholeAccount: Bool = false) {
        guard let session else { return }
        let scope: RoomListFilter = tab == .directMessages ? .people : .all
        let interrupted: HistoryEntry?
        if session.listView.tab == .mentions, activityInbox != nil {
            interrupted = history.coveredByActivity
        } else {
            interrupted = session.returningConversation(on: tab).flatMap { history.interruptedThread(in: $0, returningTo: scope) }
        }
        guard lockedSlots.state == .active, let visit = interrupted, visit.account == session.surface.key,
              visit.sidebar == scope, let place = visit.place,
              visit.threadPlace != nil || visit.target.tab != .messages || session.shownRoom == visit.room else {
            session.chooseView(tab, wholeAccount: wholeAccount)
            return
        }
        saveHistoryPlace()
        history.visit(visit)
        // A mention can show the very room that Home covered. Keep the
        // live editor and undo stack, and put the sidebar back immediately.
        if visit.target.tab == .messages, visit.threadPlace == nil ||
            (showsActivityFeedOnly && threadCard.composer?.draftKey == visit.threadPlace?.reading.timeline) {
            if activitySourceShown { closeThread(returningToActivity: false) }
            session.chooseView(tab, wholeAccount: wholeAccount)
            _ = timeline.restoreAfterPreview(place)
            refreshNavigation()
            return
        }
        showHistoryEntry(visit, direction: .back, resumingInput: true)
    }

    /// The list takes the keyboard after a rail tab only from the rail or from nothing; a click leaves the composer focused, as Slack's rail does.
    private func focusListAfterRailTab() {
        guard let window, let responder = window.firstResponder else { return }
        if responder === window || (responder as? NSView)?.isDescendant(of: shell.rail) == true {
            focus.focus(.roomList)
        }
    }

    /// The answers of keys whose item is hidden or disabled (3.29.5): ⌥⌘M for a guest with a joined conversation shown
    /// explains that guest accounts can't change alerts and sends nothing; every other key of a Fabric item that is
    /// hidden or disabled now (⌘R over a held conversation, ⌘T where the room lets the user send no reaction, ⌘4 with
    /// three favourites, ⇧⌘T on a server below v1.6) beeps through the window's alert sounds and sends nothing. The
    /// item's menu is updated first, as AppKit updates it when it matches a key, so the answer reads the facts of now.
    /// Whether the item is enabled is its target's answer, the target found as AppKit finds it (`keyTarget(of:)`): the
    /// sign-in page's container answers Back ⌘[ before the router while the page is shown. A shown, enabled item's key
    /// is left to the menu; a key no Fabric item has is left to the views.
    package func answerHiddenKey(_ event: NSEvent) -> KeyEquivalentAnswer {
        guard let (item, menu) = Self.fabricItem(for: event, in: menuBar.menu), let selector = item.action,
            let action = FabricMenuAction(selector: selector)
        else {
            return .notHandled
        }
        if menu.delegate === menuBar {
            menuBar.menuNeedsUpdate(menu)
        }
        // A hidden item that carries a command's further key (⌘= for Bigger, A147) answers its key as AppKit's menu does.
        if !item.isHidden || item.allowsKeyEquivalentWhenHidden, let target = keyTarget(of: item), Self.enables(target, item) {
            return .notHandled
        }
        let rules = menuRules
        if action == .toggleAlerts, item.isHidden, case .joined = rules.facts.conversation,
            rules.facts.capabilities.availability(of: .setRoomNotificationLevel) == .needsFullAccount
        {
            statistics.fullAccountExplanations += 1
            session?.ui.inform(L10n.guestAlertsExplanation(), on: window)
            return .handled
        }
        parts.sounds.play(.beep)
        return .handled
    }

    /// The object `item`'s action reaches from this window, as AppKit's search for the key window finds it: the item's
    /// own target when it has one, else the first object of the responder chain from the window's first responder that
    /// answers the action, else the window's delegate (the menu router); nil when nothing here answers it. The chain is
    /// read through key-value coding, as AppKit holds each next responder unretained, which the strict memory checks
    /// refuse to read directly.
    private func keyTarget(of item: NSMenuItem) -> AnyObject? {
        guard let selector = item.action else {
            return nil
        }
        if let target = item.target {
            return target.responds(to: selector) ? target : nil
        }
        var responder = window?.firstResponder
        while let current = responder {
            if current.responds(to: selector) {
                return current
            }
            responder = current.value(forKey: "nextResponder") as? NSResponder
        }
        guard let delegate = window?.delegate, delegate.responds(to: selector) else {
            return nil
        }
        return delegate
    }

    /// Whether `target` enables `item`, as AppKit's automatic enabling asks it: its menu item validation, or its user
    /// interface item validation, or enabled when it has neither.
    private static func enables(_ target: AnyObject, _ item: NSMenuItem) -> Bool {
        if let validation = target as? any NSMenuItemValidation {
            return validation.validateMenuItem(item)
        }
        if let validation = target as? any NSUserInterfaceValidations {
            return validation.validateUserInterfaceItem(item)
        }
        return true
    }

    /// The menu bar's item whose key `event` is, with the menu holding it, when it sends a Fabric action the window's
    /// router carries (the composer's formatting items are the focused text's, and AppKit's own items its own).
    private static func fabricItem(for event: NSEvent, in menu: NSMenu) -> (NSMenuItem, NSMenu)? {
        guard event.type == .keyDown, let characters = event.charactersIgnoringModifiers, !characters.isEmpty else {
            return nil
        }
        let key = MenuKeyEquivalent(characters, MenuModifiers(event.modifierFlags))
        func find(in menu: NSMenu) -> (NSMenuItem, NSMenu)? {
            for item in menu.items {
                if let submenu = item.submenu, let found = find(in: submenu) {
                    return found
                }
                guard MenuKeyEquivalent(of: item) == key, let selector = item.action, let action = FabricMenuAction(selector: selector),
                    action.routing == .window
                else {
                    continue
                }
                return (item, menu)
            }
            return nil
        }
        return find(in: menu)
    }

    /// The header's call segment (3.25.1): places a voice call while the button is ready, or answers or shows the call
    /// while it reads Join or the call is under way.
    func pressCall() {
        let rules = menuRules
        let drawn = drawnCallItem
        switch drawn {
        case .menu(.enabled): perform(.startVoiceCall)
        case .join: pressJoin()
        case .menu(.disabled), .hidden:
            // The header drew the button from the rules of its last refresh; these are the rules now, which refuse it.
            Log.voip.notice(
                "the call button's press placed no call: the call item is \(cases: drawn), the conversation \(cases: rules.facts.conversation), calls \(cases: rules.facts.calls), connection \(cases: rules.facts.connection)")
            refreshShell()
            explainRefusedCall(rules)
        }
    }

    /// The header's Join and in-call segment: answers the call ringing for the user, or brings the call window forward.
    func pressJoin(withCamera: Bool = false) {
        guard let session, let room = session.shownRoom, let call = session.calls.live[room] else {
            refusedJoin(.ended)
            return
        }
        switch menuRules.callItem {
        case .join(let join) where join.enablement == .enabled:
            let calls = session.calls
            switch join.purpose {
            case .answer:
                guard !withCamera || join.video else { return }
                tasks.spawn {
                    await calls.handle(.answer, call: call.call.call, in: room, withCamera: withCamera)
                }
            case .showCall:
                calls.reopenWindow(preferring: room)
            }
        case .join:
            refusedJoin(menuFacts.connection == .offline ? .offline : .notNow)
        case .menu, .hidden:
            refusedJoin(.ended)
        }
    }

    /// A press of Join the rule refuses now: the header draws the rule as it reads now, and the person is told why, so the
    /// press is never dropped without a word: offline, the offline line; a call that ended or left this conversation,
    /// that it ended; a call the rule refuses for now, that it cannot be joined now.
    private func refusedJoin(_ reason: JoinPillRefusal) {
        refreshShell()
        let words: String =
            switch reason {
            case .offline: BannerCopy.text(of: .offline)
            case .ended: AppCopy.joinCallEnded
            case .notNow: AppCopy.joinCallNotNow
            }
        session?.ui.inform(words, on: window)
    }

    /// The header's title and its ⋯ menu's Conversation Details…: the conversation's details in their form, the profile
    /// panel for a one-to-one conversation and the details sheet otherwise (3.13.1); it opens them and never closes them
    /// (3.7.1 item 4, 3.29.3). An invite or a preview offers no details, so nothing opens.
    func showDetails() {
        openConversationDetails()
    }

    /// The header's ⋯ menu's Conversation Details… (3.29.3): opens the details the header's title opens.
    @objc package func openConversationDetails(_ sender: Any?) {
        showDetails()
    }

    /// Whether the shown conversation offers its details: a joined or held one does; an invite, a preview or one whose
    /// facts are not read yet does not (3.7.1 item 4).
    static func offersDetails(conversation: MenuConversation) -> Bool {
        switch conversation {
        case .joined, .held: true
        case .invited, .none: false
        }
    }

    /// Conversation › Add to Favourites or Remove from Favourites on the shown conversation, as the list row's item does
    /// (3.4.5): a new favourite goes after every stored favourite, whatever the list's view, scope or page shows; when no
    /// order fits after them, the favourites are given fresh orders spread over the range in their order, the new one
    /// last.
    func togglePin() {
        guard let session, let room = session.shownRoom, case .joined(let facts) = conversation else {
            return
        }
        setFavourite(room, to: !facts.tags.contains(.favourite), in: session)
    }

    /// Conversation › Move to Low Priority or Remove from Low Priority on the shown conversation.
    func toggleLowPriority() {
        guard let session, let room = session.shownRoom, case .joined(let facts) = conversation else {
            return
        }
        setLowPriority(room, to: !facts.tags.contains(.lowPriority), in: session)
    }

    /// The shown conversation's notification level menu, which the header's bell opens (DESIGN.md 3.7.2, 3.13.4), drawn as
    /// Slack's notifications panel: a "Notify you about…" heading over the levels (the default level, Notify for all new
    /// posts where the default is mentions-only or Mentions and keywords where it is every message, and Hide Alerts), each
    /// with Slack's bell for it, the current level chosen; then Activity's two choices under More options. Nil until the
    /// room's notification state is read, or where the account may not set a room's level.
    package func notificationLevelMenu() -> NSMenu? {
        guard let state = shownNotificationState else {
            return nil
        }
        let (level, levels) = DetailsPlan.notifications(state)
        let saving = pendingNotificationLevel.flatMap { $0.room == session?.shownRoom ? $0.level : nil }
        let menu = NSMenu()
        menu.addItem(MenuCard.headingItem(L10n.headerNotifyHeading()))
        notifyLevelItems(levels, current: saving ?? level, saving: saving, action: #selector(notificationLevelChosen(_:))).forEach(menu.addItem)
        if let activity = shownFacts?.activity {
            let more = NSMenu()
            let allPosts = NSMenuItem(title: L10n.activityInboxShowRoomPosts(), action: #selector(activityRoomChoice(_:)), keyEquivalent: "")
            let threads = NSMenuItem(title: L10n.activityInboxFollowEveryThread(), action: #selector(activityRoomChoice(_:)), keyEquivalent: "")
            allPosts.target = self
            allPosts.tag = 0
            allPosts.state = activity.allPosts ? .on : .off
            threads.target = self
            threads.tag = 1
            threads.state = activity.everyThread ? .on : .off
            more.addItem(allPosts)
            more.addItem(threads)
            let options = NSMenuItem(title: L10n.headerNotifyMoreOptions(), action: nil, keyEquivalent: "")
            options.submenu = more
            options.indentationLevel = 1
            menu.addItem(.separator())
            menu.addItem(options)
        }
        return menu
    }

    /// The level rows of Slack's "Notify you about…" section, each with its bell, `current` chosen and `saving` marked as
    /// it is saved, sent to `action`; each item's tag is its level's index in `levels`.
    func notifyLevelItems(
        _ levels: DetailsNotificationMenu, current: DetailsNotificationLevel, saving: DetailsNotificationLevel?, action: Selector
    ) -> [NSMenuItem] {
        let built = DetailsNotificationMenuBuilder.menu(levels, current: current, title: nil)
        return built.items.map { item in
            built.removeItem(item)
            item.target = self
            item.action = action
            item.identifier = MenuCard.level
            if levels.levels.indices.contains(item.tag) {
                item.image = Self.levelGlyph(levels.levels[item.tag]).image(side: 20)
                if let saving, levels.levels[item.tag] == saving {
                    item.subtitle = L10n.detailsLevelSaving()
                }
            }
            return item
        }
    }

    /// Slack's bell for a level: ringing for every post, plain for mentions, struck through while alerts are hidden.
    private static func levelGlyph(_ level: DetailsNotificationLevel) -> IconOutline {
        switch level {
        case .defaultLevel(.everyMessage), .everyMessage: .levelAllPosts
        case .defaultLevel(.mentionsAndKeywords), .mentionsAndKeywords: .levelMentions
        case .hidden: .levelOff
        }
    }

    /// Activity can opt in independently of the room's desktop delivery default.
    @objc private func activityRoomChoice(_ item: NSMenuItem) {
        guard let session, let room = session.shownRoom, shownFacts?.room == room, shownFacts?.activity != nil else { return }
        let owner = session.surface.owner
        let preference = item.tag == 0 ? ActivityRoomPreference.allPosts : .everyThread
        let enabled = item.state != .on
        session.ui.spawn { [weak self] scope in
            do {
                try await owner.write { txn throws(StoreFailure) in
                    try ActivityPreferences.setRoom(room, preference: preference, to: enabled, in: &txn)
                }
            } catch {
                guard let self, self.session?.shownRoom == room else { return }
                scope.inform(L10n.activityInboxSaveFailed(), on: self.window)
            }
        }
    }

    /// The shown conversation's notification state while the bell may open its menu: a joined conversation whose state
    /// was read, on an account that may set a room's level.
    private var shownNotificationState: RoomNotificationState? {
        guard let session, case .joined(let facts) = conversation, let state = facts.notifications,
            session.capabilities.current.availability(of: .setRoomNotificationLevel) == .offered
        else {
            return nil
        }
        return state
    }

    /// A level of the bell's menu was chosen: the shown conversation takes it through the per-room notification edit, as
    /// the details sheet's Notifications pill writes it; choosing the current level writes nothing.
    @objc func notificationLevelChosen(_ sender: NSMenuItem) {
        guard let session, let room = session.shownRoom, let state = shownNotificationState else {
            return
        }
        let (current, menu) = DetailsPlan.notifications(state)
        let shown = pendingNotificationLevel.flatMap { $0.room == room ? $0.level : nil } ?? current
        guard menu.levels.indices.contains(sender.tag), menu.levels[sender.tag] != shown else {
            return
        }
        let chosen = menu.levels[sender.tag]
        let setting = DetailsPlan.setting(for: chosen)
        let alerts = session.alerts
        let ui = session.ui
        pendingNotificationLevel = (room, chosen)
        tasks.spawn { [weak self] in
            let answer = await alerts.apply(.rule(.room(room, setting)))
            if let self, let pending = self.pendingNotificationLevel, pending.room == room, pending.level == chosen {
                self.pendingNotificationLevel = nil
            }
            if case .failed(let failure) = answer {
                PressRecording.refused(.notificationLevel, failure, inform: { ui.inform($0, on: self?.window) })
            }
        }
    }

    /// Conversation › Hide Alerts or Show Alerts on the shown conversation, through the per-room notification edit.
    func toggleAlerts() {
        guard let session, let room = session.shownRoom, case .joined(let facts) = conversation, case .read(let setting) = facts.alerts else {
            return
        }
        let alerts = session.alerts
        let choice: RoomNotificationSetting =
            switch setting {
            case .muted: .defaultSetting
            case .alerting: .mute
            }
        let ui = session.ui
        tasks.spawn { [weak self] in
            if case .failed(let failure) = await alerts.apply(.rule(.room(room, choice))) {
                PressRecording.refused(.alerts, failure, inform: { ui.inform($0, on: self?.window) })
            }
        }
    }

    /// View › Show Details (⌥⌘I): opens the shown conversation's details in their form, or closes them (3.13.1).
    func toggleDetails() {
        guard lockedSlots.state == .active else {
            return
        }
        toggleConversationDetails()
    }
}

/// Reads the shown conversation's facts when a relevant projection changes.
@MainActor
final class ConversationWatch {
    /// The reads.
    private let tasks: ModelTasks

    private nonisolated static let roomInputs: Set<InputKind> = [
        .roomState, .membership, .summary, .unreadCounts, .accountData, .activityInbox, .health, .roomListOrder,
    ]
    private nonisolated static let accountInputs: Set<InputKind> = [.pushRules, .trust]

    /// The first frame and the live header follow exactly the same store changes.
    static func changes(to room: RoomId, on feed: ChangeFeed) -> CommitLatch {
        feed.latch { touches($0, room: room) }
    }

    private nonisolated static func touches(_ record: CommitRecord, room: RoomId) -> Bool {
        ChangeMatch.touches(record.changes, kinds: roomInputs, room: room)
            || ChangeMatch.touches(record.changes, kinds: accountInputs)
    }

    /// Follows `room` of `session`.
    init(session: AccountSession, room: RoomId, changed: @escaping @MainActor (ShownConversationFacts) -> Void) {
        tasks = ModelTasks(taskActivity: session.surface.feed.taskActivity)
        let commits = session.surface.feed.subscribe(Self.roomInputs.union(Self.accountInputs))
        tasks.spawn { [weak session] in
            _ = commits.drain()
            guard var current = await session?.readHeader(for: room) else { return }
            changed(current)
            for await _ in commits.wakeups {
                let records = commits.drain()
                let allowed = current.header?.access.allowedRooms ?? []
                guard records.contains(where: { record in
                    Self.touches(record, room: room) || allowed.contains { record.changes.touches([.summary], in: $0) }
                }) else { continue }
                guard let facts = await session?.readHeader(for: room) else { return }
                if facts != current {
                    current = facts
                    changed(facts)
                }
            }
        }
    }

    /// The read state the room's row would show for `counts`: read with nothing unread and no `m.marked_unread` flag,
    /// unread with anything counted or the flag set, unknown while the room is not counted.
    nonisolated static func readState(_ counts: RoomCountsReading) -> ShownReadState {
        guard case .counted(let counted) = counts else {
            return .unknown
        }
        let total = counted.total
        if total.unread.value > 0 || total.notify.value > 0 || total.highlight.value > 0 || counted.markedUnread == .yes {
            return .unread
        }
        return .read
    }

    /// The conversation's facts in one snapshot; an unreadable store reads as no conversation.
    nonisolated static func read(_ room: RoomId, of user: UserId, readers: ReaderPool) async -> ShownConversationFacts {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> ShownConversationFacts in
                let header = try ConversationMenuReads.header(of: room, for: user, in: snapshot)
                let names = try header.access.accessNames(in: snapshot)
                let name: RoomDisplayName?
                let directness: Directness?
                var record: RoomSummaryRecord?
                switch try RoomSummaryRead.summary(of: room, in: snapshot) {
                case .summarised(let summary):
                    name = summary.displayName
                    directness = summary.directness
                    record = summary
                case .notSummarised:
                    name = nil
                    directness = nil
                }
                // Who the header draws, by the one rule the sidebar and the intro follow (`ConversationFaces`): a person's
                // conversation is that person, also when the account's data does not mark it direct and after they left.
                var face = ConversationFace.room
                if let record {
                    face = try ConversationFaces.face(of: room, own: user, summary: record, in: snapshot)
                }
                let faceProfile = try face.person.map { person throws(StoreFailure) in try ConversationMenuReads.memberProfile(of: person, in: room, in: snapshot) }
                var peerIdentity: PeerIdentity?
                if let peer = face.person, peer != user {
                    peerIdentity = try TrustGraph.userIdentity(of: peer, in: snapshot) == .verified ? .verified : .notVerified
                }
                func facts(_ menu: MenuConversation, read: ShownReadState = .unknown, activity: ActivityRoomPreferences? = nil) -> ShownConversationFacts {
                    ShownConversationFacts(
                        room: room, menu: menu, header: header, name: name, directness: directness, read: read, peerIdentity: peerIdentity, face: face,
                        faceProfile: faceProfile, activity: activity, accessNames: names)
                }
                let membership = try RoomFacts(account: user).ownMembership(of: room, in: snapshot)
                switch membership {
                case .known(.invited): return facts(.invited)
                case .known(.left), .known(.banned): return facts(.held)
                case .known(.joined): break
                default: return facts(.none)
                }
                let tags = try ConversationMenuReads.tags(of: room, in: snapshot)
                let placing = try ConversationMenuReads.callPlacing(by: user, in: room, in: snapshot)
                // The room's notification state: Hide Alerts reads on through the mute override or through the room rule
                // it writes while "Notify me when my name is mentioned" is on, so the bell turns either way (3.13.4).
                let notifications = try NotificationRulesReading.room(room, of: user, in: snapshot)
                let setting: AlertsSetting = notifications.alertsHidden ? .muted : .alerting
                let read = Self.readState(try UnreadRead.counts(of: room, account: user, in: snapshot))
                let activity = try ActivityPreferences.room(room, defaultPosts: notifications.setting == .allMessages, in: snapshot)
                return facts(
                    .joined(JoinedConversationFacts(tags: tags, placing: placing, alerts: .read(setting), notifications: notifications)), read: read, activity: activity)
            }.value
        } catch {
            Log.ui.error("the shown conversation's facts could not be read: \(cases: error)")
            return ShownConversationFacts(room: room, menu: .none, header: nil, name: nil, directness: nil)
        }
    }
}

/// What the shell reads of the shown conversation: the menu's facts, the header's, the summary's name and directness,
/// its read state and how far the account trusts the one-to-one person.
nonisolated package struct ShownConversationFacts: Sendable, Equatable {
    package let room: RoomId
    package let menu: MenuConversation
    /// The header's facts, unless the store could not be read.
    package let header: StoredHeaderFacts?
    /// The summary's display name, once summarised.
    package let name: RoomDisplayName?
    /// Whether the summary lists it as a direct chat.
    package let directness: Directness?
    /// Its read state from the store's counts and `m.marked_unread` flag, which Mark as Read or Unread's title follows
    /// whether or not the list's scope lists it (3.29.3).
    package let read: ShownReadState
    /// The identity state of the one-to-one conversation's person, which Verify… is offered by; nil without one.
    package let peerIdentity: PeerIdentity?
    /// Who the header draws (`ConversationFaces`).
    package let face: ConversationFace
    /// The name and picture of the person `face` names, from their member event (a left member's last).
    package let faceProfile: StoredHeaderMember?

    let activity: ActivityRoomPreferences?
    let accessNames: [RoomId: String]

    /// Facts as read; without a face, the summary's directness and the header's sole other member decide, as the rule
    /// does for a conversation marked direct.
    package init(
        room: RoomId, menu: MenuConversation, header: StoredHeaderFacts?, name: RoomDisplayName?, directness: Directness?,
        read: ShownReadState = .unknown, peerIdentity: PeerIdentity? = nil, face: ConversationFace? = nil, faceProfile: StoredHeaderMember? = nil,
        activity: ActivityRoomPreferences? = nil, accessNames: [RoomId: String] = [:]
    ) {
        self.accessNames = accessNames
        self.room = room
        self.menu = menu
        self.header = header
        self.name = name
        self.directness = directness
        self.read = read
        self.peerIdentity = peerIdentity
        self.face = face ?? (directness == .direct ? (header?.soleOther).map(ConversationFace.person) ?? .personNotKnown : .room)
        self.faceProfile = faceProfile
        self.activity = activity
    }
}

/// Whether the user verified the one-to-one conversation's person (3.13's profile card, the header menu's Verify row):
/// only `verified` is; a pinned identity, one that changed since it was verified, or none published is not.
nonisolated package enum PeerIdentity: Sendable, Equatable {
    /// The account's user-signing key signed the person's current master key.
    case verified
    /// Anything else: Verify… is offered.
    case notVerified
}

/// What the profile menu shows of the Show When I'm Online choice.
nonisolated package struct ProfileMenuPresence: Sendable, Equatable {
    /// The header's presence line, when the choice is known.
    package let line: String?
    /// Whether Show When I'm Online is checked.
    package let checked: Bool
    /// Whether the choice was read, so the item acts.
    package let isKnown: Bool
    /// Whether the menu offers Status… and Show When I'm Online: false on a server that has presence switched off.
    package let offered: Bool

    package init(line: String?, checked: Bool, isKnown: Bool, offered: Bool = true) {
        self.line = line
        self.checked = checked
        self.isKnown = isKnown
        self.offered = offered
    }
}

/// Takes the docked call bar out of the window once its fade has run (3.25.2).
private final class DockBarRemoval: NSObject, CAAnimationDelegate {
    /// The bar that left.
    private weak var bar: NSView?

    init(_ bar: NSView) {
        self.bar = bar
    }

    /// The fade ended: the bar goes.
    nonisolated func animationDidStop(_ animation: CAAnimation, finished: Bool) {
        MainActor.assumeIsolated {
            bar?.removeFromSuperview()
        }
    }
}

/// Where the main window is, as the ring mirror's placement reads it (DESIGN.md 3.25.3); a nil fact is read from the
/// window itself.
package struct MainWindowPresence: Equatable {
    package var minimised: Bool?
    package var shownOnActiveSpace: Bool?

    /// Every fact read from the window.
    package static let unknown = MainWindowPresence(minimised: nil, shownOnActiveSpace: nil)

    package init(minimised: Bool?, shownOnActiveSpace: Bool?) {
        self.minimised = minimised
        self.shownOnActiveSpace = shownOnActiveSpace
    }
}

/// An account's own photo as the window shows it: the picture its profile names, the subscription that asks for it,
/// and the picture once decoded.
package struct OwnPhotoShown {
    /// The side the rail's own avatar draws it at, in points (3.3.4).
    static let side = FabricMetric.railTile
    /// The photo's address.
    package let uri: MxcUri
    /// The component's observation for this account.
    let picture: PersonPicture
    /// The picture once decoded.
    package var image: CGImage? {
        picture.state.pixels
    }
}

/// Why a press of the header's Join opened no call.
enum JoinPillRefusal {
    /// The Mac is offline, so a ringing call cannot be answered.
    case offline
    /// The call ended or left this conversation.
    case ended
    /// The call rule refuses joining for now.
    case notNow
}

/// Keeps the account portrait request alive for the lifetime of this menu item.
nonisolated private final class AccountPhotoMenuItem: NSMenuItem {
    /// The picture demand for as long as the item lives.
    @MainActor private var picture: PersonPicture?

    /// Binds the menu to the account's own picture.
    @MainActor func show(person user: UserId, photo: MxcUri?, from source: (any RoomAvatarImages)?, side: CGFloat) {
        let size = PersonPictureSize.avatar(side)
        let picture = PersonPicture()
        picture.changed = { [weak self] state in self?.image = state.menuImage(size: size) }
        self.picture = picture
        picture.show(user, photo: photo, from: source, size: size)
    }
}
