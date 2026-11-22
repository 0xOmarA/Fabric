internal import AppKit
internal import FabricComponents
internal import FabricAccount
internal import FabricCore
internal import FabricPresentation
internal import FabricStrings
internal import FabricUI
internal import os

/// Server Administration for a server administrator (DESIGN 3.13.16, `admin.md`, `admin.yaml`; the requirements audit's
/// item 40): the member menu and a person's ⋯ menu offer "Server Administration" after Block and Report… only where the
/// account's server grants lock or suspend in `m.account_moderation` (`AdminModeration.availability`, which also asks
/// for v1.18), for a user of the account's own server who is not the account itself. It opens a sheet over the details
/// with Suspend Account and Lock Account, each read from the server first (`GET /admin/suspend|lock/{userId}`) and
/// disabled until it answered, and the person's sessions (`GET /admin/whois/{userId}`). Suspending and locking ask first
/// and say what the person will meet; lifting either asks nothing. Each runs `edge.adminModeration` through the account's
/// owner, and the switch then shows the server's answer read again, so a refusal, said in the sheet, puts it back.
/// Handlers hold the window and the sheet weakly.
extension MainWindowController {
    /// Reads whether the account's server lets it administer its users, for the menus of the open details.
    func readServerAdministration(in session: AccountSession) {
        let moderation = session.settings.moderation
        let probe = try? UserId("@someone:\(session.surface.account.userId.server.rawValue)")
        session.ui.spawn { [weak self, weak session] _ in
            guard let probe else {
                return
            }
            // The stored facts alone: opening the details asks the server nothing (a silent server would leave the read in
            // flight for as long as the details show).
            let availability = await moderation.availability(for: probe, from: .storedFacts)
            guard let self, let session, self.session === session else {
                return
            }
            if case .offered(let kinds) = availability {
                self.details.administered = kinds
            } else {
                self.details.administered = []
            }
        }
    }

    /// The menus' "Server Administration" for `user`: nil where the server grants nothing, for another server's user and
    /// for the account itself.
    func serverAdministrationItem(of user: UserId, name: String, session: AccountSession) -> NSMenuItem? {
        let own = session.surface.account.userId
        guard !details.administered.isEmpty, user != own, user.server == own.server else {
            return nil
        }
        return DetailsMenuItem(title: L10n.serverAdminTitle()) { [weak self] in
            self?.openServerAdministration(of: user, name: name)
        }
    }

    /// Opens the Server Administration sheet of `user` over the details and reads their state and sessions.
    func openServerAdministration(of user: UserId, name: String) {
        guard let session else {
            return
        }
        let holder = Self.topmostSheet(of: details.sheetWindow ?? window)
        let sheet = ServerAdministrationSheet(
            content: ServerAdministrationContent(
                person: name, server: session.surface.account.userId.server.rawValue, suspend: .absent,
                lock: .absent, devices: nil, problem: nil),
            parentHeight: holder?.contentLayoutRect.height ?? AppKitFormViewport.defaultParentHeight)
        sheet.onSwitch = { [weak self, weak sheet] action, on in
            guard let self, let sheet else {
                return
            }
            self.askToAdminister(action, on: on, user: user, name: name, sheet: sheet)
        }
        sheet.onRetry = { [weak self, weak sheet, weak session] in
            guard let self, let sheet, let session else { return }
            self.refreshAdministration(of: user, into: sheet, session: session)
        }
        // One of the account's sheets, over the details sheet: it ends when the account leaves (`AccountUIScope.attach`).
        let sheetWindow = Self.formSheet(for: sheet, titled: L10n.serverAdminTitle())
        let presentation = session.ui.attach(sheetWindow, to: holder, as: .form) { [weak self, weak sheet] in
            if let sheet, self?.details.administration === sheet {
                self?.details.administration = nil
            }
        }
        guard let presentation else {
            return
        }
        sheet.onCancel = { [weak self, weak presentation, weak sheetWindow, weak holder] in
            self?.details.administration = nil
            presentation?.end()
            if let sheetWindow, let holder {
                AccountUIScope.end(sheetWindow, on: holder)
            }
            sheetWindow?.close()
        }
        details.administration = sheet
        refreshAdministration(of: user, into: sheet, session: session)
    }

    /// Check the live grant before making any administrator reads for the active sheet.
    private func refreshAdministration(of user: UserId, into sheet: ServerAdministrationSheet, session: AccountSession) {
        guard hasAdministration(sheet, in: session), !sheet.content.checkingAccess else { return }
        var content = sheet.content
        content.problem = nil
        content.retryRead = false
        content.checkingAccess = true
        sheet.content = content
        let moderation = session.settings.moderation
        let clock = parts.echoClock
        session.ui.spawn { [weak self, weak sheet, weak session] _ in
            let grant = await moderation.refreshAvailability(for: user)
            guard let self, let sheet, let session, self.hasAdministration(sheet, in: session) else { return }

            switch grant {
            case .read(.offered(let kinds)):
                self.details.administered = kinds
                let readings = await Self.administrationReadings(of: user, granted: kinds, moderation: moderation)
                guard self.hasAdministration(sheet, in: session), let states = readings.state else { return }
                var content = sheet.content
                content.checkingAccess = false
                switch states {
                case .read(let statuses):
                    content.lock = Self.shown(statuses.lock, was: content.lock)
                    content.suspend = Self.shown(statuses.suspension, was: content.suspend)
                    if case .read(let report)? = readings.sessions {
                        content.devices = Self.devices(of: report, now: TimeFormatter.date(of: clock.now()))
                    }
                case .failed(let failure):
                    if failure == .notAnAdministrator {
                        self.details.administered = []
                    }
                    Self.recordReadFailure(failure, in: &content)
                }
                sheet.content = content
            case .read(.notOffered):
                self.details.administered = []
                Self.endAccessRead(.notOffered, in: sheet)
            case .failed(let failure):
                if failure == .notAnAdministrator {
                    self.details.administered = []
                }
                Self.endAccessRead(failure, in: sheet)
            }
        }
    }

    /// The two independent reads made after administration is granted.
    private enum AdministrationReading: Sendable {
        /// The lock and suspension states.
        case state(AdminReading<ModerationState>)
        /// The user's sessions.
        case sessions(AdminReading<WhoIsReport>)
    }

    /// Reads moderation and sessions concurrently under the sheet's tracked activity.
    nonisolated private static func administrationReadings(of user: UserId, granted kinds: Set<ModerationKind>, moderation: AdminModeration)
        async -> (state: AdminReading<ModerationState>?, sessions: AdminReading<WhoIsReport>?)
    {
        await withTrackedTaskGroup(in: Activity.current, of: AdministrationReading.self) { group in
            group.addTask("serverAdministration.state") { .state(await moderation.state(of: user, granted: kinds)) }
            group.addTask("serverAdministration.sessions") { .sessions(await moderation.whois(of: user)) }
            var state: AdminReading<ModerationState>?
            var sessions: AdminReading<WhoIsReport>?
            while let reading = await group.next() {
                switch reading {
                case .state(let value): state = value
                case .sessions(let value): sessions = value
                }
            }
            return (state, sessions)
        }
    }

    /// The current session and active sheet both still own this result.
    private func hasAdministration(_ sheet: ServerAdministrationSheet, in session: AccountSession) -> Bool {
        self.session === session && details.administration === sheet
    }

    /// Ends the grant check with an explanation, and with Retry when the failure may clear.
    private static func endAccessRead(_ failure: AdminFailure, in sheet: ServerAdministrationSheet) {
        var content = sheet.content
        content.checkingAccess = false
        recordReadFailure(failure, in: &content)
        sheet.content = content
    }

    /// Keeps known state for a failed refresh. Definitive access denials remove the old controls and details.
    private static func recordReadFailure(_ failure: AdminFailure, in content: inout ServerAdministrationContent) {
        content.problem = sentence(of: failure)
        switch failure {
        case .connection(.offline), .connection(.noAnswer), .connection(.serverUnavailable), .connection(.unreadableAnswer):
            content.retryRead = true
        case .notAnAdministrator, .notOffered, .inactiveSubject, .notSupportedByServer:
            content.lock = .absent
            content.suspend = .absent
            content.devices = nil
        default:
            content.lock = .absent
            content.suspend = .absent
        }
    }

    /// Reads `user`'s suspension, lock and sessions into `sheet`.
    private func readAdministration(of user: UserId, into sheet: ServerAdministrationSheet, session: AccountSession) {
        let moderation = session.settings.moderation
        let clock = parts.echoClock
        session.ui.spawn { [weak sheet] _ in
            let state = await moderation.state(of: user)
            let whois = await moderation.whois(of: user)
            guard let sheet else {
                return
            }
            var content = sheet.content
            switch state {
            case .read(let read):
                content.suspend = Self.shown(read.suspension, was: content.suspend)
                content.lock = Self.shown(read.lock, was: content.lock)
            case .failed(let failure):
                content.problem = Self.sentence(of: failure)
            }
            if case .read(let report) = whois {
                content.devices = Self.devices(of: report, now: TimeFormatter.date(of: clock.now()))
            }
            sheet.content = content
        }
    }

    /// Suspend and Lock ask first, saying what the person will meet; lifting either (Unlock, lifting a suspension) asks
    /// nothing, as lifting a ban or a block does not (DESIGN 3.13.16: turning a switch off sends at once). Cancelled, the
    /// switch goes back; otherwise the change runs (`administer`).
    private func askToAdminister(_ action: ServerAdministrationAction, on: Bool, user: UserId, name: String, sheet: ServerAdministrationSheet) {
        guard let session, hasAdministration(sheet, in: session), !sheet.content.checkingAccess, !sheet.content.retryRead else {
            return
        }
        guard on else {
            administer(action, on: false, user: user, sheet: sheet, session: session)
            return
        }
        let person = UserText(name)
        let question: Confirmation =
            switch action {
            case .suspend:
                Confirmation(
                    message: L10n.serverAdminSuspendQuestion(name: person), detail: L10n.serverAdminSuspendDetail(name: person),
                    confirmTitle: L10n.serverAdminSuspendConfirm(), destructive: true)
            case .lock:
                Confirmation(
                    message: L10n.serverAdminLockQuestion(name: person), detail: L10n.serverAdminLockDetail(name: person),
                    confirmTitle: L10n.serverAdminLockConfirm(), destructive: true)
            }
        session.ui.confirm(question, on: detailsQuestionWindow) { [weak self, weak sheet, weak session] answer in
            guard let sheet else {
                return
            }
            guard case .confirmed = answer, let self, let session else {
                // The switch goes back to the server's answer it showed before.
                let content = sheet.content
                sheet.content = ServerAdministrationContent(
                    person: content.person, server: content.server, suspend: .reading, lock: content.lock, devices: content.devices, problem: nil)
                sheet.content = content
                return
            }
            self.administer(action, on: true, user: user, sheet: sheet, session: session)
        }
    }

    /// Turns `action` `on` or off for `user` through the account's owner; the switches then show the server's answers
    /// read again, so a refusal, said in the sheet, puts the switch back.
    private func administer(_ action: ServerAdministrationAction, on: Bool, user: UserId, sheet: ServerAdministrationSheet, session: AccountSession) {
        let moderation = session.settings.moderation
        let switching: ModerationSwitch = on ? .on : .off
        let act: ModerationAction =
            switch action {
            case .suspend: .suspend(switching)
            case .lock: .lock(switching)
            }
        // The act is recorded in the account's owner first, as a record the quit waits for and never cancels; following
        // it to the server's answer is ordinary work.
        session.ui.record({ await moderation.record(act, for: user) }) { [weak self, weak sheet, weak session] _, recorded in
            let outcome = await moderation.follow(recorded)
            guard let self, let sheet, let session else {
                return
            }
            var content = sheet.content
            switch outcome {
            case .done: content.problem = nil
            case .notPermittedByServer: content.problem = L10n.serverAdminNotOffered()
            case .failed(let failure): content.problem = Self.sentence(of: failure)
            }
            content.suspend = content.suspend == .absent ? .absent : .reading
            content.lock = content.lock == .absent ? .absent : .reading
            sheet.content = content
            self.readAdministration(of: user, into: sheet, session: session)
        }
    }

    /// The switch `status` reads as, `was` when the server does not grant it.
    private static func shown(_ status: ModerationStatus, was: ServerAdministrationSwitch) -> ServerAdministrationSwitch {
        switch status {
        case .known(let state): .shown(isOn: state == .on)
        case .notOffered: .absent
        }
    }

    /// What the sheet says for `failure`.
    private static func sentence(of failure: AdminFailure) -> String {
        switch failure {
        case .notAnAdministrator: L10n.serverAdminRefused()
        case .notSupportedByServer, .notOffered: L10n.serverAdminNotOffered()
        case .inactiveSubject: "This account is no longer active."
        case .connection(let notice): RoomAdminCopy.failure(.connection(notice))
        }
    }

    /// The sessions of `report`, as the sheet words them.
    private static func devices(of report: WhoIsReport, now: Date) -> [ServerAdministrationDevice] {
        report.devices.map { device in
            let caption =
                switch device.device {
                case .device(let id): id.rawValue
                case .unattributed: L10n.serverAdminNoDevice()
                }
            let connections = device.connections.map { connection in
                let lastSeen = connection.lastSeen.map { seen in
                    let when = RelativeDateTimeFormatter().localizedString(for: TimeFormatter.date(of: seen), relativeTo: now)
                    return L10n.serverAdminLastSeen(time: when)
                }
                return ServerAdministrationConnection(address: connection.ip ?? L10n.serverAdminNoAddress(), lastSeen: lastSeen, agent: connection.userAgent)
            }
            return ServerAdministrationDevice(caption: caption, connections: connections)
        }
    }
}
