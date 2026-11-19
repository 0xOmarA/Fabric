internal import AppKit
internal import FabricAccount
internal import FabricCore
internal import FabricPresentation
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import os

/// Room Settings › Moderation's Blocked Servers and Policy Server cards (DESIGN 3.18.8, 3.18.11; `server_acls.md`,
/// `policy_servers.md`; the requirements audit's item 27). Everyone who sees the tab reads the room's server ACL and
/// policy server; only power for `m.room.server_acl` (and `m.room.policy` on a server that advertises v1.18) offers the
/// edits. Blocked Servers lists the ACL's `deny` patterns with Block a Server… and Unblock, Allowed Servers its `allow`
/// patterns ("All servers" for `*`, "No servers" with the line that the conversation can't be used for an ACL that lets
/// none in) with Allow a Server… and Remove, and the IP switch its `allow_ip_literals`. Every edit is judged against the
/// account's own server before anything is sent or asked: one that would shut it out is refused with "This would remove
/// your own server from the conversation." (`ServerACLDisplay.permits`), and the engine judges it again before it queues
/// (`ServerACLEditing`). Block asks first, as DESIGN's [C68] does; Unblock writes at once and its link refuses a click
/// that only brings Fabric forward; removing an allowed server asks. The Policy Server row names the room's
/// `m.room.policy` server or None, "Not in use" when no user of it has joined; Set… opens the Set Policy Server sheet
/// (`openPolicyServerSheet`); Remove asks before clearing it. Changes go through
/// `settle`, which says a refusal or failure and reads the cards again; handlers hold the window, tab and session weakly.
extension MainWindowController {
    /// The room's ACL and policy server, read for the cards.
    nonisolated static func moderationReading(of room: RoomId, admin: RoomSettingsAdmin, capabilities: AccountCapabilities?) async -> ModerationCardsReading {
        let acl = await admin.serverACL(of: room)
        let policy: PolicyServerSetting =
            if let capabilities {
                await admin.policyServer(of: room, capabilities: capabilities)
            } else {
                .notSupported
            }
        return ModerationCardsReading(acl: acl, policy: policy)
    }

    /// The Blocked Servers card and, where the server offers it, the Policy Server card.
    func moderationCards(
        _ reading: ModerationCardsReading, actions: RoomAdminActions, tab: RoomSettingsTabController, room: RoomId, session: AccountSession
    ) -> [NSView] {
        var cards: [NSView] = []
        if let acl = aclCard(reading.acl, actions: actions, tab: tab, room: room, session: session) {
            cards.append(acl)
        }
        if let policy = policyCard(reading.policy, actions: actions, tab: tab, room: room, session: session) {
            cards.append(policy)
        }
        return cards
    }

    // MARK: Blocked Servers

    /// The Blocked Servers card; nil while the room's ACL is not known.
    private func aclCard(
        _ reading: AdminStoreReading<ServerACLDisplay>, actions: RoomAdminActions, tab: RoomSettingsTabController, room: RoomId, session: AccountSession
    ) -> NSView? {
        let acl: ServerACLDisplay?
        switch reading {
        case .read(.known(let known)): acl = known
        case .read(.confirmedAbsent): acl = nil
        case .read(.unknown), .read(.unavailable), .storeUnreadable: return nil
        }
        details.shownACL = acl
        let editable = (try? EventType("m.room.server_acl")).map { details.facts?.capabilities.sendState($0, stateKey: "") == .allowed } ?? false
        let link = { (title: String) -> (String, Selector)? in editable ? (title, #selector(RoomAdminActions.fire(_:))) : nil }
        var rows: [SettingsRow] = []
        var handlers: [@MainActor () -> Void] = []
        // A blocked server being unblocked leaves its row at once; a refusal brings it back (`unblock`).
        let deny = (acl?.deny ?? []).filter { !details.unblocking.contains($0) }
        if deny.isEmpty {
            rows.append(
                .label(
                    label: L10n.roomAdminBlockedServersTitle(), value: L10n.roomAdminNoServersBlocked(), placeholder: true, line: nil, glyph: nil, link: nil,
                    monospaced: false))
        }
        for pattern in deny {
            rows.append(
                .label(label: L10n.roomAdminBlockedServer(), value: pattern, placeholder: false, line: nil, glyph: nil, link: link(L10n.roomAdminUnblock()), monospaced: false))
            if editable {
                handlers.append { [weak self, weak tab, weak session] in
                    guard let self, let tab, let session else {
                        return
                    }
                    self.unblock(pattern, tab: tab, room: room, session: session)
                }
            }
        }
        if editable {
            rows.append(.action(symbol: .plus, title: L10n.roomAdminBlockServer(), action: #selector(RoomAdminActions.fire(_:))))
            handlers.append { [weak self, weak tab, weak session] in
                guard let self, let tab, let session else {
                    return
                }
                self.askToBlock(tab: tab, room: room, session: session)
            }
        }
        if let acl {
            if acl.allow.isEmpty {
                rows.append(
                    .label(
                        label: L10n.roomAdminAllowedServersTitle(), value: L10n.roomAdminNoServers(), placeholder: false, line: L10n.roomAdminAllowsNoServer(),
                        glyph: nil, link: nil, monospaced: false))
            }
            for pattern in acl.allow {
                rows.append(
                    .label(
                        label: L10n.roomAdminAllowedServer(), value: pattern == "*" ? L10n.roomAdminAllServers() : pattern, placeholder: false, line: nil,
                        glyph: nil, link: link(L10n.roomAdminRemove()), monospaced: false))
                if editable {
                    handlers.append { [weak self, weak tab, weak session] in
                        guard let self, let tab, let session else {
                            return
                        }
                        self.askToStopAllowing(pattern, tab: tab, room: room, session: session)
                    }
                }
            }
            if editable {
                rows.append(.action(symbol: .plus, title: L10n.roomAdminAllowServer(), action: #selector(RoomAdminActions.fire(_:))))
                handlers.append { [weak self, weak tab, weak session] in
                    guard let self, let tab, let session else {
                        return
                    }
                    self.askToAllow(tab: tab, room: room, session: session)
                }
            }
        }
        let allowsIP = acl?.allowsIPLiterals ?? true
        rows.append(
            .toggle(
                title: L10n.roomAdminIPSwitch(), line: L10n.roomAdminIPSwitchLine(), isOn: allowsIP,
                action: editable ? #selector(RoomAdminActions.fire(_:)) : nil))
        if editable {
            handlers.append { [weak self, weak tab, weak session] in
                guard let self, let tab, let session else {
                    return
                }
                self.editACL(.setAllowIPLiterals(!allowsIP), tab: tab, room: room, session: session)
            }
        }
        let card = adminCard(L10n.roomAdminBlockedServersTitle(), rows: rows, handlers: handlers, actions: actions, readOnly: !editable)
        // Unblock changes the room for others at once: a click that only brings Fabric forward does not press it.
        for link in Self.links(in: card) where link.title == L10n.roomAdminUnblock() {
            link.refusesFirstClick = true
        }
        return card
    }

    /// Every link under `view`.
    private static func links(in view: NSView) -> [LinkButton] {
        view.subviews.flatMap { child in [child as? LinkButton].compactMap(\.self) + links(in: child) }
    }

    /// Block a Server…: asks for a name or pattern, refuses one that would shut out the account's own server, then asks
    /// "Block example.org?" before the edit queues.
    private func askToBlock(tab: RoomSettingsTabController, room: RoomId, session: AccountSession) {
        let question = Confirmation(message: L10n.roomAdminBlockServerQuestion(), detail: L10n.roomAdminServerPatternDetail(), confirmTitle: L10n.roomAdminNext())
        session.ui.askForText(question, placeholder: L10n.roomAdminServerPlaceholder(), initial: "", on: detailsQuestionWindow) { [weak self] answer in
            guard case .confirmed(let text) = answer, let self else {
                return
            }
            let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let pattern = try? ACLPattern(typed) else {
                session.ui.inform(L10n.roomAdminNotAPattern(), on: self.detailsQuestionWindow)
                return
            }
            guard self.keepsOwnServer(after: .add(.deny, pattern), session: session) else {
                session.ui.inform(L10n.roomAdminOwnServerShutOut(), on: self.detailsQuestionWindow)
                return
            }
            let block = Confirmation(
                message: L10n.roomAdminBlockQuestion(server: typed), detail: L10n.roomAdminBlockDetail(server: typed), confirmTitle: L10n.roomAdminBlockConfirm(),
                destructive: true)
            session.ui.confirm(block, on: self.detailsQuestionWindow) { [weak self] answer in
                guard case .confirmed = answer else {
                    return
                }
                self?.editACL(.add(.deny, pattern), tab: tab, room: room, session: session)
            }
        }
    }

    /// Unblock on a blocked server: lifting a block asks nothing (DESIGN 3.18.1: a list's − writes at once). The row
    /// leaves at once and the pattern's removal from `deny` queues; once the server answered the card is read again,
    /// so a refusal, said in the window, brings the row back.
    private func unblock(_ text: String, tab: RoomSettingsTabController, room: RoomId, session: AccountSession) {
        guard let pattern = try? ACLPattern(text) else {
            return
        }
        details.unblocking.insert(text)
        loadRoomAdmin(into: tab, room: room, session: session)
        let admin = session.surface.admin.roomSettings
        runAdminEdit({ await admin.editServerACL(.remove(.deny, pattern), in: room) }, in: session) { [weak self, weak tab, weak session] in
            guard let self, self.details.room == room else {
                return
            }
            self.details.unblocking.remove(text)
            if let tab, let session {
                self.loadRoomAdmin(into: tab, room: room, session: session)
            }
        }
    }

    /// Allow a Server…: asks for a name or pattern and adds it to `allow`.
    private func askToAllow(tab: RoomSettingsTabController, room: RoomId, session: AccountSession) {
        let question = Confirmation(message: L10n.roomAdminAllowServerQuestion(), detail: L10n.roomAdminServerPatternDetail(), confirmTitle: L10n.roomAdminAllowConfirm())
        session.ui.askForText(question, placeholder: L10n.roomAdminServerPlaceholder(), initial: "", on: detailsQuestionWindow) { [weak self] answer in
            guard case .confirmed(let text) = answer, let self else {
                return
            }
            guard let pattern = try? ACLPattern(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                session.ui.inform(L10n.roomAdminNotAPattern(), on: self.detailsQuestionWindow)
                return
            }
            self.editACL(.add(.allow, pattern), tab: tab, room: room, session: session)
        }
    }

    /// Remove on an allowed server: refused at once when the rest would shut out the account's own server, otherwise
    /// asked first.
    private func askToStopAllowing(_ text: String, tab: RoomSettingsTabController, room: RoomId, session: AccountSession) {
        guard let pattern = try? ACLPattern(text) else {
            return
        }
        guard keepsOwnServer(after: .remove(.allow, pattern), session: session) else {
            session.ui.inform(L10n.roomAdminOwnServerShutOut(), on: detailsQuestionWindow)
            return
        }
        let shown = text == "*" ? L10n.roomAdminAllServers() : text
        let question = Confirmation(
            message: L10n.roomAdminStopAllowingQuestion(server: shown), detail: L10n.roomAdminStopAllowingDetail(), confirmTitle: L10n.roomAdminRemove(),
            destructive: true)
        session.ui.confirm(question, on: detailsQuestionWindow) { [weak self] answer in
            guard case .confirmed = answer else {
                return
            }
            self?.editACL(.remove(.allow, pattern), tab: tab, room: room, session: session)
        }
    }

    /// Queues `patch` through the engine, which judges it again against the latest ACL, and settles it.
    private func editACL(_ patch: ServerACLPatch, tab: RoomSettingsTabController, room: RoomId, session: AccountSession) {
        let admin = session.surface.admin.roomSettings
        settle(tab: tab, room: room, session: session) {
            await admin.editServerACL(patch, in: room)
        }
    }

    /// Whether the room's ACL as the cards last read it, with `patch` applied, still lets the account's own server take
    /// part (`server_acls.md`): no ACL starts from `allow ["*"]`, as the first edit writes it.
    private func keepsOwnServer(after patch: ServerACLPatch, session: AccountSession) -> Bool {
        let current = details.shownACL ?? ServerACLDisplay(allow: ["*"], deny: [], allowsIPLiterals: true)
        var allow = current.allow
        var deny = current.deny
        var literals = current.allowsIPLiterals
        switch patch {
        case .add(.allow, let pattern): allow.append(pattern.rawValue)
        case .add(.deny, let pattern): deny.append(pattern.rawValue)
        case .remove(.allow, let pattern): allow.removeAll { $0 == pattern.rawValue }
        case .remove(.deny, let pattern): deny.removeAll { $0 == pattern.rawValue }
        case .setAllowIPLiterals(let flag): literals = flag
        }
        return ServerACLDisplay(allow: allow, deny: deny, allowsIPLiterals: literals).permits(session.surface.account.userId.server)
    }

    // MARK: Policy Server

    /// The Policy Server card on a server that advertises v1.18; on an older one only a policy server the room already
    /// names, read-only, with the line that this server does not check with it; nil otherwise and while the room's state is
    /// not read.
    private func policyCard(
        _ setting: PolicyServerSetting, actions: RoomAdminActions, tab: RoomSettingsTabController, room: RoomId, session: AccountSession
    ) -> NSView? {
        let state: PolicyServerState
        switch setting {
        case .supported(let supported):
            state = supported
        case .notCheckedByServer(let naming):
            let row = SettingsRow.label(
                label: L10n.roomAdminPolicyRow(), value: naming.server.rawValue, placeholder: false, line: L10n.roomAdminPolicyNotChecked(), glyph: nil,
                link: nil, monospaced: false)
            return adminCard(L10n.roomAdminPolicyTitle(), rows: [row], handlers: [], actions: actions, readOnly: true)
        case .notSupported, .notRead:
            return nil
        }
        let changeable = state.change == .changeable
        let value: String
        var line: String?
        var named: ServerName?
        switch state.current {
        case .none:
            value = L10n.roomAdminPolicyNone()
        case .named(let naming):
            value = naming.server.rawValue
            named = naming.server
            if naming.usage == .notInUse {
                line = L10n.roomAdminPolicyNotInUse(server: naming.server.rawValue)
            }
        }
        var rows: [SettingsRow] = [
            .label(
                label: L10n.roomAdminPolicyRow(), value: value, placeholder: named == nil, line: line, glyph: nil,
                link: changeable ? (L10n.roomAdminPolicySet(), #selector(RoomAdminActions.fire(_:))) : nil, monospaced: false)
        ]
        var handlers: [@MainActor () -> Void] = []
        if changeable {
            handlers.append { [weak self, weak tab, weak session] in
                guard let self, let tab, let session else {
                    return
                }
                self.openPolicyServerSheet(tab: tab, room: room, session: session)
            }
            if let named {
                rows.append(.action(symbol: nil, title: L10n.roomAdminPolicyRemove(), action: #selector(RoomAdminActions.fire(_:))))
                handlers.append { [weak self, weak tab, weak session] in
                    guard let self, let tab, let session else {
                        return
                    }
                    self.askToRemovePolicyServer(named, tab: tab, room: room, session: session)
                }
            }
        }
        return adminCard(L10n.roomAdminPolicyTitle(), rows: rows, handlers: handlers, actions: actions, readOnly: !changeable)
    }

    /// Set…: the Set Policy Server sheet (DESIGN 3.18.8), one of the account's sheets over the details. Each name typed
    /// is checked: no user of that server joined to the room, and nothing is read and the sheet says who must join;
    /// otherwise the server's well-known key is read and shown with what the server will do, and Use Server names it
    /// (`setPolicyServer`, which saves the key as read) and closes the sheet.
    private func openPolicyServerSheet(tab: RoomSettingsTabController, room: RoomId, session: AccountSession) {
        let readers = session.surface.readers
        let user = session.surface.account.userId
        let admin = session.surface.admin.roomSettings
        let offers = PolicyServerOffers()
        let sheet = PolicyServerSheet()
        sheet.check = { typed in
            guard let server = try? ServerName(typed) else {
                return .notAServer
            }
            let present = try? await readers.read { snapshot throws(StoreFailure) in
                try RoomPolicyServer.hasJoinedMember(on: server, in: room, facts: RoomFacts(account: user), in: snapshot)
            }.value
            guard present == true else {
                return .needsMember(server: server.rawValue)
            }
            guard case .success(let offer) = await admin.lookUpPolicyServer(server) else {
                return .notOffered(server: server.rawValue)
            }
            offers.byServer[server.rawValue] = offer
            return .offered(server: server.rawValue, key: offer.ed25519Key)
        }
        sheet.use = { [weak self, weak tab, weak session] server in
            guard let self, let tab, let session, let offer = offers.byServer[server] else {
                return
            }
            self.settle(tab: tab, room: room, session: session) {
                await admin.setPolicyServer(offer, in: room)
            }
        }
        let holder = Self.topmostSheet(of: details.sheetWindow ?? window)
        let sheetWindow = Self.formSheet(for: sheet, titled: L10n.roomAdminPolicySetQuestion())
        let presentation = session.ui.attach(sheetWindow, to: holder, as: .form) { [weak self, weak sheet] in
            if let sheet, self?.details.policySheet === sheet {
                self?.details.policySheet = nil
            }
        }
        guard let presentation else {
            return
        }
        sheet.onCancel = { [weak self, weak presentation, weak sheetWindow, weak holder] in
            self?.details.policySheet = nil
            self?.details.policySheetWatch = nil
            presentation?.end()
            if let sheetWindow, let holder {
                AccountUIScope.end(sheetWindow, on: holder)
            }
            sheetWindow?.close()
        }
        details.policySheet = sheet
        details.policySheetWatch = PolicySheetMembersWatch(session: session, room: room, sheet: sheet)
    }

    /// Remove: asks "Stop Using policy.example.org?", then clears `m.room.policy` without contacting the server.
    private func askToRemovePolicyServer(_ server: ServerName, tab: RoomSettingsTabController, room: RoomId, session: AccountSession) {
        let question = Confirmation(
            message: L10n.roomAdminPolicyRemoveQuestion(server: server.rawValue), detail: L10n.roomAdminPolicyRemoveDetail(), confirmTitle: L10n.roomAdminRemove(),
            destructive: true)
        session.ui.confirm(question, on: detailsQuestionWindow) { [weak self, weak tab, weak session] answer in
            guard case .confirmed = answer, let self, let tab, let session else {
                return
            }
            let admin = session.surface.admin.roomSettings
            self.settle(tab: tab, room: room, session: session) {
                await admin.removePolicyServer(in: room)
            }
        }
    }
}

/// Follows the room's state while the Set Policy Server sheet shows (DESIGN 3.18.8): when a user of the typed server
/// joins, the sheet checks the name again and reads the key (`PolicyServerSheet.membersChanged`).
@MainActor
final class PolicySheetMembersWatch {
    /// The follow.
    private let tasks = ModelTasks()

    /// Follows `room` of `session` for `sheet`.
    init(session: AccountSession, room: RoomId, sheet: PolicyServerSheet) {
        let commits = session.surface.feed.subscribe(RoomSettingsWatch.kinds)
        tasks.spawn { [weak sheet] in
            var wakeups = commits.wakeups.makeAsyncIterator()
            while await wakeups.next() != nil {
                let records = commits.drain()
                guard records.contains(where: { ChangeMatch.touches($0.changes, kinds: RoomSettingsWatch.kinds, room: room) }) else {
                    continue
                }
                guard let sheet else {
                    return
                }
                sheet.membersChanged()
            }
        }
    }
}

/// The offers the Set Policy Server sheet read, by server name, so Use Server saves the key the sheet showed.
@MainActor
final class PolicyServerOffers {
    /// The offers read.
    var byServer: [String: PolicyServerOffer] = [:]
}

/// What Moderation's Blocked Servers and Policy Server cards read.
struct ModerationCardsReading: Sendable {
    /// The room's server ACL.
    let acl: AdminStoreReading<ServerACLDisplay>
    /// The room's policy server setting.
    let policy: PolicyServerSetting
}
