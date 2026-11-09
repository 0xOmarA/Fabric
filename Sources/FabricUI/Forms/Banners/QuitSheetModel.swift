internal import FabricPresentation
package import FabricCore
package import FabricRuntime

/// An account whose notifications would stop or worsen if Fabric quit now (PN 1.10.4): the account, how the
/// sheet names it, and its `EffectiveNotificationState` before quitting.
nonisolated package struct QuitConcern: Sendable, Equatable {
    /// The account.
    package let account: AccountKey
    /// How the sheet names the account (its user ID, shown as an identifier, not as user text).
    package let name: String
    /// What its notifications are like now.
    package let state: EffectiveNotificationState

    /// A concern about `account`.
    package init(account: AccountKey, name: String, state: EffectiveNotificationState) {
        self.account = account
        self.name = name
        self.state = state
    }

    /// The problem that makes quitting worse, absent when the account is fine or turned off by the user.
    package var problem: DeliveryProblem? {
        switch state {
        case .onlyWhileOpen(let problem), .degraded(let problem): problem
        case .on, .off: nil
        }
    }
}

/// Remembers which reasons the user chose not to be asked about again (PN 1.10.4 "Don't ask again" per reason).
///
/// UI state only: it changes whether a sheet is shown, never whether anything is delivered, so it may live in the
/// UI database and may be lost with it (ES 1.8.14).
nonisolated package protocol QuitPromptSuppression: Sendable {
    /// The stable codes (`DeliveryProblem.code`) the user stopped being asked about.
    func suppressedCodes() async -> Set<String>
    /// Adds `codes` to the reasons the user stopped being asked about.
    func suppress(_ codes: Set<String>) async
}

/// One reason on the quit sheet, with the accounts it concerns.
nonisolated package struct QuitReason: Sendable, Equatable {
    /// The problem all these accounts share.
    package let problem: DeliveryProblem
    /// The accounts, in the order they were given.
    package let accounts: [QuitConcern]
    /// Whether the user ticked "Don't ask again" for this reason.
    package let dontAskAgain: Bool

    /// The reason's stable code.
    package var code: String {
        problem.code
    }
}

/// What the quit sheet shows.
nonisolated package struct QuitSheetContent: Sendable, Equatable {
    /// The reasons, most important first (PN 1.10.1's order).
    package let reasons: [QuitReason]
    /// Whether the list of accounts could not be read: the reasons are those of the accounts read last, and the sheet
    /// says so.
    package var accountsUnreadable = false
}

/// What the user decided.
nonisolated package enum QuitDecision: Sendable, Equatable {
    /// Do not quit; carry out this fix.
    case fix(BannerButton)
    /// Quit; the reasons ticked "Don't ask again" were remembered.
    case quit
    /// Do not quit and fix nothing (Cancel, Escape, ⌘.).
    case cancel
}

/// Where the quit sheet stands.
nonisolated package enum QuitSheetState: Sendable, Equatable {
    /// The sheet is shown.
    case asking(QuitSheetContent)
    /// The user decided; the sheet closes.
    case decided(QuitDecision)
}

/// The sheet `applicationShouldTerminate` shows when quitting would leave background delivery unavailable or worse
/// (ES 1.8.11, PN 1.10.4): "Fabric won't show notifications while it's closed: <reason>." with Fix and Quit
/// Anyway, and a "Don't ask again" per reason, so a message missed after quitting is always a consequence the user
/// saw. The sheet is only built when some concern has a reason the user has not silenced.
///
/// ```swift
/// if let sheet = await QuitSheetModel.prepare(concerns: concerns, suppression: store) { show(sheet) }
/// ```
package final class QuitSheetModel: StateModel<QuitSheetState> {
    /// Remembers the silenced reasons.
    private let suppression: any QuitPromptSuppression
    /// The task root.
    private let tasks = ModelTasks()

    /// The sheet for `content`.
    private init(content: QuitSheetContent, suppression: any QuitPromptSuppression) {
        self.suppression = suppression
        super.init(.asking(content))
        settles(on: tasks)
    }

    /// The sheet for the reasons of `concerns` the user has not silenced, or `nil` when there is nothing to ask; with
    /// `accountsUnreadable`, the concerns are those of the accounts read last, which the sheet says.
    package static func prepare(concerns: [QuitConcern], suppression: any QuitPromptSuppression, accountsUnreadable: Bool = false) async -> QuitSheetModel? {
        let silenced = await suppression.suppressedCodes()
        let concerning = concerns.filter { $0.problem != nil && !silenced.contains($0.problem?.code ?? "") }
        var seen = Set<String>()
        let problems = concerning.compactMap(\.problem).sorted { $0.rank < $1.rank }.filter { seen.insert($0.code).inserted }
        let reasons = problems.map { problem in
            QuitReason(problem: problem, accounts: concerning.filter { $0.problem?.code == problem.code }, dontAskAgain: false)
        }
        guard !reasons.isEmpty else {
            return nil
        }
        return QuitSheetModel(content: QuitSheetContent(reasons: reasons, accountsUnreadable: accountsUnreadable), suppression: suppression)
    }

    /// Ticks or unticks "Don't ask again" for the reason with `code`.
    package func toggleDontAskAgain(code: String) {
        guard case .asking(let content) = state else {
            return
        }
        move(
            to: .asking(
                QuitSheetContent(
                    reasons: content.reasons.map {
                        $0.code == code ? QuitReason(problem: $0.problem, accounts: $0.accounts, dontAskAgain: !$0.dontAskAgain) : $0
                    })))
    }

    /// "Fix": do not quit, and carry out the fix of the most important reason.
    package func fix() {
        guard case .asking(let content) = state else {
            return
        }
        let button = content.reasons.lazy.compactMap { BannerContent.button(for: $0.problem) }.first ?? .showSettings(.notifications)
        move(to: .decided(.fix(button)))
    }

    /// The fix of the reason with `code`: do not quit, and carry out that reason's fix (the quit alert's fix buttons).
    package func fix(code: String) {
        guard case .asking(let content) = state, let reason = content.reasons.first(where: { $0.code == code }) else {
            return
        }
        move(to: .decided(.fix(BannerContent.button(for: reason.problem) ?? .showSettings(.notifications))))
    }

    /// Cancel: do not quit and change nothing.
    package func cancel() {
        guard case .asking = state else {
            return
        }
        move(to: .decided(.cancel))
    }

    /// "Quit Anyway": remember the ticked reasons, then quit.
    package func quitAnyway() {
        guard case .asking(let content) = state else {
            return
        }
        let codes = Set(content.reasons.filter(\.dontAskAgain).map(\.code))
        let suppression = suppression
        tasks.spawn { [weak self] in
            await suppression.suppress(codes)
            self?.move(to: .decided(.quit))
        }
    }
}
