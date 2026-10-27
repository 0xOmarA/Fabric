internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricRuntime
internal import FabricSync
internal import FabricUI
internal import os

/// The timeline row actions that need the store or a question (Delete, View Source) and the destinations that need the
/// server or a surface of their own (ES 1.8.2, 1.8.5): a room or event link that names its room by alias, a link to a
/// room the account has not joined, and a user's profile.
extension MainWindowController {
    /// A row's Delete: asks first; once confirmed, the event is redacted through the account's inbox, with no reason (the
    /// question has no reason field; W14.6's Remove… asks for one).
    func deleteEvent(_ event: EventId, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let actions = session.actions
        let question = Confirmation(message: AppCopy.deleteQuestion, detail: AppCopy.deleteDetail, confirmTitle: AppCopy.deleteConfirm)
        parts.prompts.confirm(question, on: window) { [weak self] answer in
            guard case .confirmed = answer else {
                return
            }
            self?.tasks.spawn {
                do {
                    try await actions.redact(event, in: timeline.room, reason: .none)
                } catch {
                    Log.ui.error("a deletion could not be recorded: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }

    /// A row's View Source: the event's stored JSON in a window of its own.
    func showSource(of event: EventId, in timeline: TimelineKey) {
        guard let session, session.surface.key == timeline.account else {
            return
        }
        let actions = session.actions
        tasks.spawn { [weak self] in
            let text: String
            switch await actions.source(of: event) {
            case .source(let json): text = json
            case .notStored, .unreadable: text = AppCopy.sourceUnavailable
            }
            self?.presentSource(SourceWindowController(event: event.rawValue, text: text))
        }
    }

    /// Opens a room named by `alias` in `account`, at `event` when the link named one: the alias is resolved by the server
    /// first; a joined room opens at once, any other only after the user agreed to join it.
    func openAlias(_ alias: RoomAlias, of account: AccountKey, via: [ServerName], event: EventId?) {
        tasks.spawn { [weak self] in
            guard let self, let session = await self.session(of: account) else {
                Log.ui.notice("a room link named an account whose store cannot be read")
                return
            }
            switch await session.surface.links.resolve(alias) {
            case .room(let room, let servers):
                self.openLinkedRoom(room, of: session, via: via + servers, event: event)
            case .unresolved:
                self.statistics.unresolvedLinks += 1
                self.parts.prompts.inform(AppCopy.aliasUnknown, on: self.window)
            }
        }
    }

    /// Shows `user`'s profile in the inspector, switching the window to `account` first when needed.
    func showProfile(_ user: UserId, of account: AccountKey) {
        tasks.spawn { [weak self] in
            guard let self, let session = await self.session(of: account) else {
                Log.ui.notice("a user link named an account whose store cannot be read")
                return
            }
            if self.session !== session {
                self.show(session: session)
            }
            let profile = UserProfileController(
                user: user, buttons: UserProfileButton.offered(by: session.capabilities.current),
                actions: UserProfileActions(
                    message: { [weak self] user in self?.openDirectMessage(with: user, in: session) },
                    verify: { [weak self] user in self?.verify(user, in: session) }, report: { [weak self] user in self?.presentReport(.user(user)) }))
            self.inspector.show(.profile(user), controller: profile)
            self.inspectorItem.isCollapsed = false
            self.parts.recording.record(.navigated(.profile(account, user)))
            profile.show(await session.profileLookup(of: user))
        }
    }

    /// Opens `room` of `session`'s account: at once when joined, otherwise after the user agreed to join it through `via`.
    private func openLinkedRoom(_ room: RoomId, of session: AccountSession, via: [ServerName], event: EventId?) {
        let links = session.surface.links
        let access = session.capabilities.current.tokenAccess
        let account = session.surface.key
        let anchor: TimelineAnchor = event.map(TimelineAnchor.around) ?? .liveEnd
        let record: NavigationRecord = event.map { NavigationRecord.event(account, room, $0) } ?? .room(account, room)
        tasks.spawn { [weak self] in
            if case .joined = await links.membership(of: room) {
                self?.show(room, of: account, anchor: anchor, thread: .main, record: record)
                return
            }
            let question = Confirmation(message: AppCopy.joinQuestion, detail: AppCopy.joinDetail, confirmTitle: AppCopy.joinConfirm)
            self?.parts.prompts.confirm(question, on: self?.window) { [weak self] answer in
                guard case .confirmed = answer else {
                    return
                }
                self?.tasks.spawn { [weak self] in
                    switch await links.join(room, via: via, access: access) {
                    case .joined:
                        self?.show(room, of: account, anchor: anchor, thread: .main, record: record)
                    case .refused(let refusal):
                        self?.parts.prompts.inform(GuestCopy.joinRefusal(refusal), on: self?.window)
                    case .notRecorded, .stoppedWaiting:
                        return
                    }
                }
            }
        }
    }

    /// The session of `account`: the shown one, or the one opened for it.
    private func session(of account: AccountKey) async -> AccountSession? {
        if let session, session.surface.key == account {
            return session
        }
        return await openAccount(account)
    }

    /// Puts a View Source window on screen and keeps it until it closes.
    private func presentSource(_ controller: SourceWindowController) {
        sources.append(controller)
        statistics.sourcesShown += 1
        if case .onScreen = parts.presentation {
            controller.showWindow(nil)
        }
    }
}
