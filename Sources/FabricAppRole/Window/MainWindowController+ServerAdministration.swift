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
/// owner. The switch keeps the last confirmed value while the server settles it.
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
        var content = ServerAdministrationContent(
            person: name, server: session.surface.account.userId.server.rawValue, suspend: .absent,
            lock: .absent, devices: nil, problem: nil)
        content.offline = session.health.isOffline
        content.revocableAccount = session.surface.account.userId.rawValue
        let sheet = ServerAdministrationSheet(
            content: content, parentHeight: holder?.contentLayoutRect.height ?? AppKitFormViewport.defaultParentHeight,
            parentWidth: holder?.contentLayoutRect.width ?? ServerAdministrationLayout.preferredWidth)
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

    /// Updates the active account's sheet when its existing network path changes.
    func refreshAdministrationReachability(for session: AccountSession) {
        guard let sheet = details.administration, hasAdministration(sheet, in: session),
              sheet.content.offline != session.health.isOffline else { return }
        sheet.content.offline = session.health.isOffline
        let content = sheet.content
        if !content.offline, !content.checkingAccess, content.problem == nil, content.devices == nil, content.lock == .absent, content.suspend == .absent {
            sheet.onRetry?()
        }
    }

    /// Checks the live grant, then publishes each corresponding read as it finishes.
    private func refreshAdministration(of user: UserId, into sheet: ServerAdministrationSheet, session: AccountSession) {
        guard hasAdministration(sheet, in: session), !session.health.isOffline, !sheet.content.checkingAccess,
              sheet.content.pendingActions.isEmpty else { return }
        var content = sheet.content
        content.problem = nil
        content.retryRead = false
        content.readingSessions = false
        content.readingActions.removeAll()
        content.checkingAccess = true
        sheet.content = content
        let read = sheet.beginRead()
        let moderation = session.settings.moderation
        let clock = parts.echoClock
        session.ui.spawn { [weak self, weak sheet, weak session] _ in
            let grant = await moderation.refreshAvailability(for: user)
            guard let self, let sheet, let session, self.hasAdministration(sheet, in: session), sheet.readGeneration == read else { return }
            switch grant {
            case .read(.offered(let kinds)):
                self.details.administered = kinds
                var content = sheet.content
                content.checkingAccess = false
                content.readingSessions = true
                for (kind, action) in [(ModerationKind.suspend, ServerAdministrationAction.suspend), (.lock, .lock)] {
                    if kinds.contains(kind) {
                        content.readingActions.insert(action)
                        if content.state(for: action) == .absent { content.setState(.reading, for: action) }
                    } else {
                        content.setState(.absent, for: action)
                    }
                }
                sheet.content = content
                await Self.administrationReadings(of: user, granted: kinds, moderation: moderation) { [weak self, weak sheet, weak session] reading in
                    guard let self, let sheet, let session, self.hasAdministration(sheet, in: session), sheet.readGeneration == read else {
                        return false
                    }
                    if case .status(_, .failed(.notAnAdministrator)) = reading {
                        await self.recheckAdministrationGrant(of: user, in: sheet, session: session, retainingValues: false)
                        return false
                    }
                    return self.showAdministrationReading(reading, in: sheet, now: TimeFormatter.date(of: clock.now()))
                }
            case .read(.notOffered):
                self.details.administered = []
                Self.endAccessRead(.notOffered, in: sheet)
            case .failed(let failure):
                if failure == .notAnAdministrator { self.details.administered = [] }
                Self.endAccessRead(failure, in: sheet)
            }
        }
    }

    /// A response that can arrive without waiting for any of the other reads.
    private enum AdministrationReading: Sendable {
        /// One offered state.
        case status(ServerAdministrationAction, AdminReading<ModerationSwitch>)
        /// The optional list of sessions.
        case sessions(AdminReading<WhoIsReport>)
    }

    /// Publishes each read under this sheet’s tracked activity.
    nonisolated private static func administrationReadings(
        of user: UserId, granted: Set<ModerationKind>, moderation: AdminModeration,
        publish: @escaping @MainActor @Sendable (AdministrationReading) async -> Bool
    ) async {
        await withTrackedTaskGroup(in: Activity.current, of: AdministrationReading.self) { group in
            if granted.contains(.suspend) {
                group.addTask("serverAdministration.suspend") { .status(.suspend, await moderation.currentSwitch(.suspend, of: user, granted: granted)) }
            }
            if granted.contains(.lock) {
                group.addTask("serverAdministration.lock") { .status(.lock, await moderation.currentSwitch(.lock, of: user, granted: granted)) }
            }
            group.addTask("serverAdministration.sessions") { .sessions(await moderation.whois(of: user)) }
            while let reading = await group.next() {
                if !(await publish(reading)) {
                    group.cancelAll()
                    break
                }
            }
        }
    }

    /// Returns false when a terminal denial means no pending response may repopulate the sheet.
    private func showAdministrationReading(_ reading: AdministrationReading, in sheet: ServerAdministrationSheet, now: Date) -> Bool {
        var content = sheet.content
        var keepReading = true
        switch reading {
        case .status(let action, .read(let state)):
            content.readingActions.remove(action)
            if !content.pendingActions.contains(action) { content.setState(.shown(isOn: state == .on), for: action) }
        case .status(let action, .failed(let failure)):
            content.readingActions.remove(action)
            switch failure {
            case .connection:
                if content.state(for: action) == .reading { content.setState(.absent, for: action) }
                content.problem = L10n.serverAdminReadFailed(name: UserText(content.person))
                content.retryRead = true
            default:
                Self.recordReadFailure(failure, in: &content)
                keepReading = false
            }
        case .sessions(.read(let report)):
            content.readingSessions = false
            content.devices = Self.devices(of: report, now: now)
        case .sessions(.failed):
            content.readingSessions = false
        }
        sheet.content = content
        return keepReading
    }

    /// Separates another administrator from a revoked grant, using one fresh capability reply or the last known grant.
    private func recheckAdministrationGrant(of user: UserId, in sheet: ServerAdministrationSheet, session: AccountSession, retainingValues: Bool) async {
        let previous = details.administered
        let generation = sheet.beginRead()
        var content = sheet.content
        content.checkingAccess = true
        Self.finishAdministrationReads(in: &content)
        content.devices = nil
        sheet.content = content
        let refreshed = await session.settings.moderation.refreshAvailability(for: user)
        guard hasAdministration(sheet, in: session), sheet.readGeneration == generation else { return }

        let offered: Set<ModerationKind>
        switch refreshed {
        case .read(.offered(let kinds)): offered = kinds
        case .read(.notOffered(.factsUnknown)), .failed: offered = previous
        case .read(.notOffered): offered = []
        }
        details.administered = offered
        content = sheet.content
        content.checkingAccess = false
        if offered.isEmpty {
            Self.recordReadFailure(.notAnAdministrator, in: &content)
        } else {
            content.problem = L10n.serverAdminOtherAdministrator(name: UserText(content.person), server: content.server)
            content.commandsRefused = true
            if !retainingValues { Self.clearAdministration(in: &content) }
        }
        sheet.content = content
    }

    /// Finishes incomplete reads and drops values the server has never confirmed.
    private static func finishAdministrationReads(in content: inout ServerAdministrationContent) {
        content.readingActions.removeAll()
        content.readingSessions = false
        if content.suspend == .reading { content.suspend = .absent }
        if content.lock == .reading { content.lock = .absent }
    }

    /// Removes values the current sheet can no longer show after a definitive read refusal.
    private static func clearAdministration(in content: inout ServerAdministrationContent) {
        finishAdministrationReads(in: &content)
        content.suspend = .absent
        content.lock = .absent
        content.devices = nil
        content.pendingActions.removeAll()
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
        finishAdministrationReads(in: &content)
        if case .connection = failure {
            content.problem = L10n.serverAdminReadFailed(name: UserText(content.person))
            content.retryRead = true
        } else {
            content.problem = sentence(of: failure, in: content)
            content.accessRevoked = failure == .notAnAdministrator
            content.commandsRefused = true
            content.retryRead = false
            clearAdministration(in: &content)
        }
    }

    /// Suspend and Lock ask first, saying what the person will meet; lifting either (Unlock, lifting a suspension) asks
    /// nothing, as lifting a ban or a block does not (DESIGN 3.13.16: turning a switch off sends at once). Cancelled, the
    /// switch goes back; otherwise the change runs (`administer`).
    private func askToAdminister(_ action: ServerAdministrationAction, on: Bool, user: UserId, name: String, sheet: ServerAdministrationSheet) {
        guard let session, hasAdministration(sheet, in: session), !session.health.isOffline, !sheet.content.checkingAccess, !sheet.content.retryRead,
              !sheet.content.commandsRefused, !sheet.content.pendingActions.contains(action), !sheet.content.readingActions.contains(action),
              case .shown(let current) = sheet.content.state(for: action), current != on else {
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
            guard case .confirmed = answer, let self, let sheet, let session else { return }
            self.administer(action, on: true, user: user, sheet: sheet, session: session)
        }
    }

    /// Runs one confirmed change while the affected control retains its last server value.
    private func administer(_ action: ServerAdministrationAction, on: Bool, user: UserId, sheet: ServerAdministrationSheet, session: AccountSession) {
        guard hasAdministration(sheet, in: session), !session.health.isOffline, !sheet.content.checkingAccess, !sheet.content.retryRead,
              !sheet.content.commandsRefused, !sheet.content.pendingActions.contains(action), !sheet.content.readingActions.contains(action),
              case .shown(let current) = sheet.content.state(for: action), current != on else { return }
        var content = sheet.content
        content.problem = nil
        content.pendingActions.insert(action)
        sheet.content = content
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
            guard let self, let sheet, let session, self.hasAdministration(sheet, in: session) else { return }
            var content = sheet.content
            guard content.pendingActions.remove(action) != nil else { return }
            switch outcome {
            case .done:
                content.setState(.shown(isOn: on), for: action)
            case .notPermittedByServer:
                content.setState(.absent, for: action)
                content.problem = L10n.serverAdminNotOffered()
            case .failed(.notAnAdministrator):
                sheet.content = content
                if !content.checkingAccess, !content.commandsRefused {
                    await self.recheckAdministrationGrant(of: user, in: sheet, session: session, retainingValues: true)
                }
                return
            case .failed(.inactiveSubject):
                content.problem = Self.sentence(of: .inactiveSubject, in: content)
                content.commandsRefused = true
                _ = sheet.beginRead()
                Self.finishAdministrationReads(in: &content)
                content.devices = nil
            case .failed(let failure):
                content.problem = Self.sentence(of: failure, in: content)
            }
            sheet.content = content
        }
    }

    /// What the sheet says for `failure`.
    private static func sentence(of failure: AdminFailure, in content: ServerAdministrationContent) -> String {
        switch failure {
        case .notAnAdministrator:
            if let account = content.revocableAccount {
                "Administration data on \(content.server) is unavailable to \(account)."
            } else {
                L10n.serverAdminLostAccess(server: content.server) + " Administration data is unavailable."
            }
        case .notSupportedByServer, .notOffered: L10n.serverAdminNotOffered()
        case .inactiveSubject: L10n.serverAdminInactiveSubject(name: UserText(content.person), server: content.server)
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
