package import FabricAccount
package import FabricCore
package import FabricNotify
package import FabricStore
internal import os

/// One reconciliation of the agent's health notices (PN 1.10.2, 1.10.3): the `fab1.h.` notifications in the
/// notification center made equal to the notices wanted now, with `health_notice` recording what was shown.
///
/// A pass reads the delivered list first and the records second (the read order of PN 1.8.3), lets the pure
/// `HealthNoticePlanner` decide, removes, adds, and records. The delivered list decides, so a recreated or
/// rolled-back `agent.sqlite` never re-alerts. It needs no sealing key and no account store. The one permission is
/// read (`beforeAdds`, PN 1.8.1) only when the plan has adds, so a pass that only removes or records never asks the
/// notification center for it. Only rows whose content changed are written, so a pass that confirms what is shown
/// writes nothing to `agent.sqlite`. Passes must not overlap (each reads, then adds on the strength of what it read);
/// `HealthNoticer` serialises the passes it runs.
///
/// An add that cannot be made (the permission does not allow posting, the presenter failed, the request could not
/// be built) leaves that scope's record as it was, so the next pass tries again; a removal is always made, since a
/// notice whose scope is healthy must go even while nothing may be added.
///
/// ```swift
/// let notices = HealthNotices(presenter: presenter, records: agentStore, renderer: renderer, authorization: monitor)
/// let pass = await notices.reconcile(wanted: [notice])
/// if !pass.isComplete { retryLater() }
/// await notices.setAside()                     // a UI role holds app.lock
/// ```
package actor HealthNotices {
    /// The bundle's presenter.
    private let presenter: any NotificationPresenter
    /// `agent.sqlite`, whose `health_notice` rows the pass reads and writes.
    private let records: AgentStatusStore
    /// Renders the notices' text.
    private let renderer: NotificationTextRenderer
    /// The one notification permission, read before adds.
    private let authorization: AuthorizationMonitor

    /// Notices shown through `presenter`, recorded in `records`, rendered with `renderer`, added only while
    /// `authorization` allows posting.
    package init(presenter: any NotificationPresenter, records: AgentStatusStore, renderer: NotificationTextRenderer, authorization: AuthorizationMonitor) {
        self.presenter = presenter
        self.records = records
        self.renderer = renderer
        self.authorization = authorization
    }

    /// Makes the delivered health notices equal to `wanted`, adding only while the permission allows posting. The
    /// scopes in `holding` are left as they are: their delivered notices are neither removed nor confirmed and their
    /// records not touched, because whether their problem is still there is not known yet (an account no source has
    /// reported on since the process started, PN 1.10.3).
    package func reconcile(wanted: [HealthNotice], holding: Set<HealthScope> = []) async -> HealthNoticePass {
        await apply { delivered, known in
            HealthNoticePlanner.plan(
                delivered: delivered.filter { notification in (try? notification.identifier.healthScope).map { !holding.contains($0) } ?? true },
                wanted: wanted.filter { !holding.contains($0.scope) }, records: known.filter { !holding.contains($0.scope) })
        }
    }

    /// Removes every delivered health notice because a UI role holds `app.lock`, recording each as set aside so the
    /// next pass after the app quits restores it without an alert if its problem is still there.
    package func setAside() async -> HealthNoticePass {
        await apply { delivered, known in HealthNoticePlanner.setAside(delivered: delivered, records: known) }
    }

    /// One pass: the delivered list, then the records, then the plan `planning` makes of them, applied and recorded.
    private func apply(_ planning: ([DeliveredNotification], [HealthNoticeRecord]) -> HealthNoticePlan) async -> HealthNoticePass {
        let delivered: [DeliveredNotification]
        do {
            delivered = try await presenter.delivered()
        } catch {
            Log.notifications.error("health notices: the delivered list could not be read: \(String(describing: error), privacy: .public)")
            return HealthNoticePass(added: [], removed: [], recorded: 0, withheld: [], shortfalls: [.deliveredListUnreadable(error)])
        }
        let known: [HealthNoticeRecord]
        do {
            known = try await records.healthNoticeRecords()
        } catch {
            Log.notifications.error("health notices: the records could not be read: \(String(describing: error), privacy: .public)")
            return HealthNoticePass(added: [], removed: [], recorded: 0, withheld: [], shortfalls: [.recordsUnreadable(error)])
        }
        let plan = planning(delivered, known)
        if !plan.removals.isEmpty {
            await presenter.remove(plan.removals)
        }
        let posting = plan.adds.isEmpty ? NoticePosting.notAllowed : await currentPosting()
        var added: [NotificationIdentifier] = []
        var shortfalls: [HealthNoticeShortfall] = []
        var unshown: Set<HealthScope> = []
        var withheld: Set<HealthScope> = []
        for add in plan.adds {
            switch await self.add(add, posting: posting) {
            case .added(let identifier):
                added.append(identifier)
            case .notAllowed:
                unshown.insert(add.notice.scope)
                withheld.insert(add.notice.scope)
            case .failed(let failure):
                unshown.insert(add.notice.scope)
                shortfalls.append(.addFailed(add.notice.scope, failure))
            }
        }
        let outcome = plan.records.filter { !($0.state == .shown && unshown.contains($0.scope)) && !known.contains($0) }
        var recorded = outcome.count
        do {
            try await records.writeHealthNoticeRecords(outcome)
        } catch {
            Log.notifications.error("health notices: the records could not be written: \(String(describing: error), privacy: .public)")
            shortfalls.append(.recordsUnwritten(error))
            recorded = 0
        }
        if !added.isEmpty || !plan.removals.isEmpty {
            Log.notifications.notice("health notices: \(added.count, privacy: .public) added, \(plan.removals.count, privacy: .public) removed")
        }
        return HealthNoticePass(added: added, removed: plan.removals, recorded: recorded, withheld: withheld, shortfalls: shortfalls)
    }

    /// Whether adds may be made now: the permission read before adds (reused when read less than a second ago).
    private func currentPosting() async -> NoticePosting {
        switch await authorization.read(.beforeAdds) {
        case .authorized: .allowed
        case .alertsOff, .denied, .notDetermined: .notAllowed
        }
    }

    /// Adds one planned notice when `posting` allows it.
    private func add(_ add: HealthNoticeAdd, posting: NoticePosting) async -> NoticeAddResult {
        guard case .allowed = posting else {
            return .notAllowed
        }
        let request: PresenterRequest
        do {
            request = try add.notice.request(renderer: renderer, alerting: add.alerting)
        } catch {
            Log.notifications.fault("health notices: a notice request could not be built")
            return .failed(.malformedNotice)
        }
        do {
            try await presenter.add(request)
        } catch {
            Log.notifications.error("health notices: an add failed: \(String(describing: error), privacy: .public)")
            return .failed(.presenter(error))
        }
        return .added(request.identifier)
    }
}

/// Whether a pass may add notices: only while the one permission allows posting (PN 1.10.3).
private enum NoticePosting: Sendable, Equatable {
    /// Adds are made.
    case allowed
    /// Nothing is added (the permission does not allow it); removals still happen.
    case notAllowed
}

/// What one pass did, and what it could not do.
package struct HealthNoticePass: Sendable, Equatable {
    /// The notices added, in the plan's order.
    package let added: [NotificationIdentifier]
    /// The notices removed.
    package let removed: [NotificationIdentifier]
    /// How many `health_notice` rows were written (only rows whose content changed).
    package let recorded: Int
    /// The scopes whose planned add was not made because the permission does not allow posting: not a failure (the
    /// pass is complete), but a pass after the permission changes must still add them, so the noticer does not take
    /// such a pass as settled.
    package let withheld: Set<HealthScope>
    /// What failed; a pass with any is retried.
    package let shortfalls: [HealthNoticeShortfall]

    /// A pass that did nothing: it read neither the delivered list nor the records (`HealthNoticer` found the wanted
    /// notices settled, or the app's notices already set aside).
    package static let untouched = HealthNoticePass(added: [], removed: [], recorded: 0, withheld: [], shortfalls: [])

    /// Whether the pass did everything it planned.
    package var isComplete: Bool {
        shortfalls.isEmpty
    }

    /// Whether the delivered notices match the wanted ones after this pass: it finished, and no add waits for the
    /// permission. Until the wanted notices change, another pass would plan nothing (PN 1.10.3).
    package var settles: Bool {
        isComplete && withheld.isEmpty
    }
}

/// One thing a pass could not do.
package enum HealthNoticeShortfall: Sendable, Equatable {
    /// The delivered list could not be read: nothing was done.
    case deliveredListUnreadable(PresenterFailure)
    /// The records could not be read: nothing was done.
    case recordsUnreadable(StoreFailure)
    /// The registry could not be read, so the wanted notices are unknown: nothing was done.
    case registryUnreadable(RegistryFailure)
    /// A scope's notice could not be added; its record is unchanged.
    case addFailed(HealthScope, NoticeAddFailure)
    /// The records could not be written; the delivered list corrects them at the next pass.
    case recordsUnwritten(StoreFailure)
}

/// Why a notice could not be added.
package enum NoticeAddFailure: Sendable, Equatable {
    /// The presenter failed.
    case presenter(PresenterFailure)
    /// The notice's request could not be built (a broken invariant of the identifier encoder).
    case malformedNotice
}

/// What adding one planned notice did.
private enum NoticeAddResult {
    /// Added under this identifier.
    case added(NotificationIdentifier)
    /// Not attempted: the permission does not allow posting.
    case notAllowed
    /// Attempted and failed.
    case failed(NoticeAddFailure)
}
