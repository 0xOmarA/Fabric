internal import AppKit
internal import FabricAccount
internal import FabricAPI
internal import FabricCore
internal import FabricPresentation
internal import FabricStrings
internal import FabricSync
internal import FabricUI

/// The room forms Room Info and a profile open (ES 1.8.1): Invite, Report and the space explorer, FabricUI's forms over
/// the shown account's backends, each a sheet on the window like New Room and Join Room.
extension MainWindowController {
    /// Saving or cancelling the first-day editor returns directly to the conversation.
    func presentTopic(for timeline: TimelineModel, in session: AccountSession) {
        let room = timeline.key.room
        let forms = session.surface.forms
        session.ui.spawn { [weak self, weak session, weak timeline] ui in
            let reading = await forms.currentSettings(of: room)
            guard let self, let session, let timeline, self.session === session,
                self.timeline.model === timeline, session.shownRoom == room, case .joined = self.conversation,
                self.form == nil, self.details.opening == nil, self.window?.attachedSheet == nil
            else { return }
            guard case .settings(let settings) = reading else {
                ui.inform(L10n.detailsUnreadable(), on: self.window)
                return
            }
            guard IntroSetup.topic.isOffered(to: session.capabilities.current, in: timeline.roomCapabilities.current) else {
                ui.inform(L10n.composerRefusedTopic(), on: self.window)
                return
            }
            let model = RoomSettingsModel(
                room: room, settings: settings, editor: forms.settings, capabilities: session.capabilities,
                server: session.surface.account.userId.server.rawValue, time: self.parts.time)
            let editor = SettingsEditSheet(model: model, kind: .topic, roomAddress: self.formAddress(of: room, in: session))
            editor.onCancel = { [weak self, weak editor] in
                guard let self, let editor, self.form?.window.contentViewController === editor else { return }
                self.closeForm()
            }
            self.present(.roomTopic(editor), titled: settings.topic.isEmpty ? FormsCopy.addATopic : FormsCopy.editTopic, in: ui, controller: editor)
        }
    }

    /// Room Info › Invite People: Add People to `room`, titled with its name and join-rule glyph (a space's name alone),
    /// naming the account's server while its user directory is read (DESIGN.md 3.17.3).
    func presentInvite(to room: RoomId) {
        guard let session else {
            return
        }
        let server = session.surface.account.userId.server
        let model = InviteModel(
            room: room, inviter: session.surface.admin.inviter, people: session.surface.admin.people(for: session.capabilities.current),
            hints: InviteHints(capabilities: session.capabilities.current, server: server), time: parts.time)
        offerEmailInvitations(in: model, of: session)
        followInvitePermission(of: model, in: room, session: session)
        let title = inviteTitle(of: room, in: session)
        let photos = SuggestionPhotoSource(images: session.avatars)
        present(
            .invite(model), titled: title?.heading ?? FormsCopy.addPeople, in: session.ui,
            controller: FormHosting.invite(model, title: title, server: server.rawValue, photos: photos, avatars: session.avatars) { [weak self] in self?.closeForm() })
    }

    /// Keeps Add People's Add on the room's rules while the form shows (C-87; rule 2: no control the room cannot
    /// honour): a change of power levels that takes the account's right to invite away turns Add off and says so, and
    /// one that gives it back turns it on, without the person trying first. Rules not read yet leave Add as it was.
    func followInvitePermission(of model: InviteModel, in room: RoomId, session: AccountSession) {
        guard let rules = session.roomCapabilities(of: room) else {
            return
        }
        model.follows = rules
        follow(rules, into: model)
    }

    /// Applies `rules` to `model` and again whenever they change, while both live.
    private func follow(_ rules: RoomCapabilitiesModel, into model: InviteModel) {
        let verdict = withObservationTracking {
            rules.current.invite(.notAMember)
        } onChange: { [weak self, weak rules, weak model] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self, weak rules, weak model] in
                    guard let self, let rules, let model, model.follows === rules else {
                        return
                    }
                    self.follow(rules, into: model)
                }
            }
        }
        switch verdict {
        case .allowed: model.mayInvite = true
        case .denied: model.mayInvite = false
        case .unknown: break
        }
    }

    /// Lets Add People take email addresses (DESIGN 3.17.4) while the account's identity server is chosen and its terms
    /// accepted, as the account's identity server row last read them and once more after reading them again; a guest's
    /// form never does (the identity server's token needs `POST /openid/request_token`).
    func offerEmailInvitations(in model: InviteModel, of session: AccountSession) {
        guard session.capabilities.current.tokenAccess == .member else {
            return
        }
        let row = session.settings.identityServer
        let inviter = AddressInviter(
            identity: session.surface.identity, follower: IntentFollower(readers: session.surface.readers, feed: session.surface.feed),
            user: session.surface.account.userId)
        model.addresses = row.emailInvitations ? inviter : nil
        tasks.spawn { [weak model] in
            await row.refresh(readingSuggestion: false)
            model?.addresses = row.emailInvitations ? inviter : nil
        }
    }

    /// Lets New Room's People step take email addresses under the same rule as Add People (`offerEmailInvitations`).
    func offerEmailInvitees(in model: CreateRoomModel, of session: AccountSession) {
        guard session.capabilities.current.tokenAccess == .member else {
            return
        }
        let row = session.settings.identityServer
        model.offer = model.offer.invitingByEmail(row.emailInvitations)
        tasks.spawn { [weak model] in
            await row.refresh(readingSuggestion: false)
            if let model {
                model.offer = model.offer.invitingByEmail(row.emailInvitations)
            }
        }
    }

    /// Preserve the header's identifying address through the final action.
    private func formAddress(of room: RoomId, in session: AccountSession) -> String? {
        if let shown = header.content, shown.conversation == room.rawValue, let address = shown.addressLabel { return address.full }
        return session.list.displayed.first { $0.id == room }?.addressLabel?.full
    }

    /// Prefer the room being shown, falling back to the sidebar when needed.
    func inviteTitle(of room: RoomId, in session: AccountSession) -> InviteTitle? {
        if let name = spaceName(of: room, in: session) {
            return InviteTitle(name: name, glyph: nil)
        }
        let facts = shownFacts?.room == room ? shownFacts : nil
        let glyph: SymbolName = facts?.header?.access == .publicRoom ? .number : .lock
        if let facts {
            return InviteTitle(name: conversationName(of: room, facts: facts, in: session), glyph: glyph, address: formAddress(of: room, in: session))
        }
        guard let item = session.list.displayed.first(where: { $0.id == room }) else {
            return nil
        }
        return InviteTitle(name: RoomListText.title(item.title, locale: parts.locale), glyph: glyph, address: item.addressLabel?.full)
    }

    /// The rail's name of the space `room`, nil when the rail shows no such space.
    func spaceName(of room: RoomId, in session: AccountSession) -> String? {
        session.rail.displayed.firstIndex { $0.id == room }.flatMap(session.rail.title(at:))
    }

    /// Room Info › Report Room and a profile's Report User: the report form of `target`.
    func presentReport(_ target: ReportTarget) {
        guard let session, offered(.report, in: session) else {
            return
        }
        let model = ReportModel(target: target, reporter: session.surface.admin.reporter, time: parts.time)
        let subject = reportSubject(target, in: session)
        present(
            .report(model), titled: subject.title, in: session.ui,
            controller: FormHosting.report(model, subject: subject, avatars: session.avatars, block: reportBlock(target, in: session)) { [weak self] in
                self?.closeForm()
            })
        // The report belongs to its conversation or to the details from which it was opened.
        switch target {
        case .event(let room, _):
            keepForm(about: room, of: session.surface.key, details: false)
        case .room(let room):
            keepForm(about: room, of: session.surface.key, details: true)
        case .user:
            if let room = details.room, details.account == session.surface.key {
                keepForm(about: room, of: session.surface.key, details: true)
            }
        }
    }

    /// A sent person report's Block: where the account may block that person (not itself, not already blocked), "Block
    /// <name>…", which closes the report and asks the details' Block question (C-162); nil for any other report.
    private func reportBlock(_ target: ReportTarget, in session: AccountSession) -> (title: String, run: () -> Void)? {
        guard case .user(let user) = target, session.capabilities.current.availability(of: .ignoreUser) == .offered,
            user != session.surface.account.userId, details.facts?.ignored.contains(user) != true
        else {
            return nil
        }
        let name = personName(of: user)
        return (L10n.detailsBlockPerson(name: UserText(name)), { [weak self] in
            self?.closeForm()
            self?.confirmBlock(user, name: name)
        })
    }

    /// Names the target from the window that offered the report and the account that will submit it.
    private func reportSubject(_ target: ReportTarget, in session: AccountSession) -> ReportSubject {
        let server = session.surface.account.userId.server
        switch target {
        case .event(_, let event):
            return ReportSubject(target: target, server: server, preview: deletePreview(of: event))
        case .room(let room):
            return ReportSubject(target: target, server: server, name: inviteTitle(of: room, in: session)?.name)
        case .user(let user):
            let profile = details.personPage?.content
            let displayedPanel = details.panel?.content
            let panel = details.panelPerson
            let member = details.feed?.shown?.groups.lazy.flatMap(\.members).first { $0.id == user }
            let name: String?
            if let profile, profile.userID == user.rawValue {
                name = profile.name
            } else if let panel, panel.user == user {
                name = panel.name
            } else if let displayedPanel, displayedPanel.userID == user.rawValue {
                name = displayedPanel.name
            } else if let peer = details.facts?.peer, peer.user == user {
                name = member?.name ?? peer.name
            } else {
                name = member?.name
            }
            return ReportSubject(target: target, server: server, name: name)
        }
    }

    /// Browse Conversations (the Space menu, Room Info › Explore Space): the explorer of `space` in the conversation
    /// card, as the directory shows (3.16.3, A101), loading its first page, titled with the space's name and its topic
    /// in the header's second row. Opening a joined conversation leaves it; Escape, Back and Close return to what the
    /// card showed before.
    func presentSpaceExplorer(of space: RoomId, titled pickedName: String? = nil) {
        guard let session, offered(.browseSpace, in: session), session.drawsInWindow else {
            return
        }
        // A space explored before starts from the rows it showed then, refreshed behind them; only a first visit loads empty.
        let model = session.spaceExplorers[space]
            ?? SpaceExplorerModel(space: space, browser: session.surface.admin.spaces(access: session.capabilities.current.tokenAccess), time: parts.time)
        session.spaceExplorers[space] = model
        let facts = shownFacts?.room == space ? shownFacts : nil
        let name = pickedName ?? spaceName(of: space, in: session) ?? facts.map { conversationName(of: space, facts: $0, in: session) } ?? ""
        let account = session.surface.key
        // From the rail the shown conversation is not the space: the list's header already read the space's topic (A102).
        let listedTopic: String? = if case .space(let shown, _, let topic) = session.list.scope, shown == space { topic } else { nil }
        let page = SpaceBrowserPageController(model: model, spaceName: name, topic: facts?.header?.topic ?? listedTopic)
        page.avatars = session.avatars
        page.showAsk = { [presentation = parts.presentation] in presentation.showPopover($0, from: $1) }
        page.openJoined = { [weak self, weak page] room in
            guard let self, let page, self.spaceBrowserPage === page else { return }
            self.navigate(to: .link(account, RoomLink(room: .room(room), event: nil, via: [], intent: .open)))
        }
        page.close = { [weak self] in self?.leaveRoomBrowserPage() }
        offerRemoval(from: space, on: page, in: session)
        mountRoomBrowser(.space(page), in: session)
    }

    /// Closes the form shown: its sheet ends on the window it is on (also while it is still queued behind another of
    /// that window's sheets). A password sheet that waited for it shows then, unless `presentingHeld` is off because
    /// another form takes its place at once (the sheet then waits for that one).
    package func closeForm(presentingHeld: Bool = true) {
        if case .serverSupport(let model)? = form?.kind {
            model.cancel()
        }
        guard let shown = form else {
            return
        }
        form = nil
        shown.presentation.end()
        if let parent = shown.parent {
            AccountUIScope.end(shown.window, on: parent)
        }
        shown.window.close()
        shown.onClose?()
        if presentingHeld {
            presentHeldStage()
        }
    }
}
