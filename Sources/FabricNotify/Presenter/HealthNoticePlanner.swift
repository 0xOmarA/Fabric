package import FabricCore

/// The reconciliation of health notices against the delivered list (PN 1.10.2, 1.10.3), pure so that the agent's
/// `HealthNoticer` only reads, applies and records.
///
/// It sees only the `fab1.h.` prefix and uses the read order of PN 1.8.3: the delivered list (read first) decides,
/// and the `health_notice` records only say what was last shown, so a recreated or rolled-back `agent.sqlite`
/// never re-alerts:
///
/// | Wanted notice | Delivered with its problem | Delivered with another problem or no tag | Not delivered |
/// |---------------|----------------------------|------------------------------------------|---------------|
/// | record shows this problem | recorded, no add | replaced silently | not re-added (the user removed it) |
/// | record set this problem aside | recorded, no add | replaced silently | restored silently |
/// | record shows or set aside another problem | recorded, no add | replaced with an alert | added with an alert |
/// | no record (or withdrawn) | recorded, no add | replaced silently | added with an alert |
///
/// A delivered notice whose scope is not wanted (healthy again) is removed and recorded withdrawn. While the app
/// holds `app.lock`, `setAside` removes every delivered notice and records it set aside, so a notice the user saw
/// comes back without a second alert once the app quits if its problem is still there (PN 1.10.3: re-posted with an
/// alert only for a different problem); a notice the user removed stays removed. `catchingUp` states never produce a
/// wanted notice, so they never appear here.
///
/// ```swift
/// let plan = HealthNoticePlanner.plan(delivered: try await presenter.delivered(), wanted: notices, records: rows)
/// let forApp = HealthNoticePlanner.setAside(delivered: try await presenter.delivered(), records: rows)
/// ```
package enum HealthNoticePlanner {
    /// The plan for `wanted` given the delivered list and the records.
    package static func plan(delivered: [DeliveredNotification], wanted: [HealthNotice], records: [HealthNoticeRecord]) -> HealthNoticePlan {
        var deliveredTags: [HealthScope: NotificationMarker] = [:]
        var deliveredIdentifiers: [HealthScope: NotificationIdentifier] = [:]
        for notification in delivered {
            guard let scope = try? notification.identifier.healthScope else {
                continue
            }
            deliveredTags[scope] = notification.marker
            deliveredIdentifiers[scope] = notification.identifier
        }
        let recorded = Dictionary(records.map { ($0.scope, $0) }, uniquingKeysWith: { first, _ in first })
        let wantedScopes = Set(wanted.map(\.scope))
        var adds: [HealthNoticeAdd] = []
        var outcome: [HealthNoticeRecord] = []
        for notice in wanted {
            let record = recorded[notice.scope]
            let lastVisible = record.flatMap { $0.state == .withdrawn ? nil : $0.problem }
            switch deliveredTags[notice.scope] {
            case .healthNotice(let tag)? where tag.problem == notice.problem:
                break
            case .healthNotice?, .plain?:
                let newProblem = lastVisible.map { $0 != notice.problem } ?? false
                adds.append(HealthNoticeAdd(notice: notice, alerting: newProblem ? .alert : .silent))
            case nil:
                switch (record?.state, lastVisible == notice.problem) {
                case (.shown?, true):
                    continue
                case (.setAside?, true):
                    adds.append(HealthNoticeAdd(notice: notice, alerting: .silent))
                case (.shown?, false), (.setAside?, false), (.withdrawn?, _), (nil, _):
                    adds.append(HealthNoticeAdd(notice: notice, alerting: .alert))
                }
            }
            outcome.append(HealthNoticeRecord(scope: notice.scope, problem: notice.problem, state: .shown))
        }
        var removals: [NotificationIdentifier] = []
        for (scope, identifier) in deliveredIdentifiers where !wantedScopes.contains(scope) {
            removals.append(identifier)
        }
        for record in records where !wantedScopes.contains(record.scope) && record.state != .withdrawn {
            outcome.append(HealthNoticeRecord(scope: record.scope, problem: record.problem, state: .withdrawn))
        }
        return HealthNoticePlan(adds: adds, removals: removals.sorted { $0.rawValue < $1.rawValue }, records: outcome)
    }

    /// The plan while the app holds `app.lock`: every delivered notice removed, and recorded set aside with the
    /// problem it showed (its tag; the record's problem for a notice without one), so it can return quietly after
    /// the app quits. Records of notices that are not delivered (removed by the user, or withdrawn) are kept.
    package static func setAside(delivered: [DeliveredNotification], records: [HealthNoticeRecord]) -> HealthNoticePlan {
        let recorded = Dictionary(records.map { ($0.scope, $0) }, uniquingKeysWith: { first, _ in first })
        var removals: [NotificationIdentifier] = []
        var outcome: [HealthNoticeRecord] = []
        var covered: Set<HealthScope> = []
        for notification in delivered {
            guard let scope = try? notification.identifier.healthScope else {
                continue
            }
            removals.append(notification.identifier)
            guard covered.insert(scope).inserted else {
                continue
            }
            let shownProblem: HealthProblemCode?
            switch notification.marker {
            case .healthNotice(let tag): shownProblem = tag.problem
            case .plain: shownProblem = recorded[scope].flatMap { $0.state == .withdrawn ? nil : $0.problem }
            }
            if let problem = shownProblem {
                outcome.append(HealthNoticeRecord(scope: scope, problem: problem, state: .setAside))
            }
        }
        return HealthNoticePlan(adds: [], removals: removals.sorted { $0.rawValue < $1.rawValue }, records: outcome)
    }
}

/// What the agent does to its health notices.
package struct HealthNoticePlan: Sendable, Equatable {
    /// Notices to add.
    package let adds: [HealthNoticeAdd]
    /// Notices to remove.
    package let removals: [NotificationIdentifier]
    /// The `health_notice` rows to write.
    package let records: [HealthNoticeRecord]
}

/// One notice to add.
package struct HealthNoticeAdd: Sendable, Equatable {
    /// The notice.
    package let notice: HealthNotice
    /// With a banner and sound, or quietly.
    package let alerting: HealthNoticeAlerting
}

/// One `health_notice` row (PN 1.10.2).
package struct HealthNoticeRecord: Sendable, Equatable {
    /// The scope.
    package let scope: HealthScope
    /// The problem last shown.
    package let problem: HealthProblemCode
    /// Whether it is shown.
    package let state: HealthNoticeState

    /// A record from its parts.
    package init(scope: HealthScope, problem: HealthProblemCode, state: HealthNoticeState) {
        self.scope = scope
        self.problem = problem
        self.state = state
    }
}

/// `health_notice.shown`.
package enum HealthNoticeState: Int64, Sendable, Equatable, CaseIterable {
    /// Shown.
    case shown = 1
    /// Withdrawn: the scope recovered.
    case withdrawn = 2
    /// Removed because the app holds `app.lock`; restored without an alert for the same problem once it quits.
    case setAside = 3
}
