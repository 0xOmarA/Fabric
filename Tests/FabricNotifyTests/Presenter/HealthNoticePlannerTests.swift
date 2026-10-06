import FabricCore
import FabricNotify
import Testing

/// Health notices reconcile against the delivered list first (PN 1.10.2, 1.10.3): a notice already listed for its
/// problem is recorded without an add, a changed problem re-alerts, a problem the records already showed is never
/// re-alerted after a rollback or a dismissal, and a healthy scope's notice is removed.
struct HealthNoticePlannerTests {
    /// An account.
    static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// Two problems.
    static let stalled = try! HealthProblemCode("syncStalled")
    /// Another problem.
    static let outdated = try! HealthProblemCode("agentOutdated")

    /// A delivered notice of `scope` with `problem`.
    static func delivered(_ scope: HealthScope, _ problem: HealthProblemCode) throws -> DeliveredNotification {
        DeliveredNotification(identifier: try .health(scope), marker: .healthNotice(HealthNoticeTag(scope: scope, problem: problem)))
    }

    /// A wanted notice of `scope` with `problem`.
    static func wanted(_ scope: HealthScope, _ problem: HealthProblemCode) -> HealthNotice {
        HealthNotice(scope: scope, problem: problem, text: .agentPaused)
    }

    /// The table of the planner, one scope per row.
    @Test func plannerFollowsTheDeliveredListAndTheRecords() throws {
        // Arrange
        let listedSame = HealthScope.agent
        let changed = HealthScope.account(Self.account)
        let rolledBack = HealthScope.account(try AccountKey("0123456789abcdef0123456789abcde1"))
        let dismissed = HealthScope.account(try AccountKey("0123456789abcdef0123456789abcde2"))
        let new = HealthScope.account(try AccountKey("0123456789abcdef0123456789abcde3"))
        let healthy = HealthScope.account(try AccountKey("0123456789abcdef0123456789abcde4"))
        let delivered = [
            try Self.delivered(listedSame, Self.stalled), try Self.delivered(changed, Self.stalled), try Self.delivered(rolledBack, Self.outdated),
            try Self.delivered(healthy, Self.stalled),
            DeliveredNotification(identifier: try NotificationIdentifier("fab1.0123456789abcdef0123456789abcdef.a1b2c3d4.e.7.42.0"), marker: .plain),
        ]
        let records = [
            HealthNoticeRecord(scope: changed, problem: Self.stalled, state: .shown),
            HealthNoticeRecord(scope: rolledBack, problem: Self.stalled, state: .shown),
            HealthNoticeRecord(scope: dismissed, problem: Self.stalled, state: .shown),
            HealthNoticeRecord(scope: healthy, problem: Self.stalled, state: .shown),
        ]
        let wanted = [
            Self.wanted(listedSame, Self.stalled), Self.wanted(changed, Self.outdated), Self.wanted(rolledBack, Self.stalled),
            Self.wanted(dismissed, Self.stalled), Self.wanted(new, Self.stalled),
        ]

        // Act
        let plan = HealthNoticePlanner.plan(delivered: delivered, wanted: wanted, records: records)
        let adds = Dictionary(uniqueKeysWithValues: plan.adds.map { ($0.notice.scope, $0.alerting) })

        // Assert
        #expect(adds[listedSame] == nil)
        #expect(adds[changed] == .alert)
        #expect(adds[rolledBack] == .silent)
        #expect(adds[dismissed] == nil)
        #expect(adds[new] == .alert)
        #expect(plan.adds.count == 3)
        #expect(plan.removals == [try NotificationIdentifier.health(healthy)])
        #expect(plan.records.contains(HealthNoticeRecord(scope: healthy, problem: Self.stalled, state: .withdrawn)))
        #expect(plan.records.contains(HealthNoticeRecord(scope: changed, problem: Self.outdated, state: .shown)))
        #expect(plan.records.filter { $0.state == .shown }.map(\.scope) == [listedSame, changed, rolledBack, new])
    }

    /// When the app holds `app.lock` nothing is wanted: every delivered notice is removed and recorded withdrawn.
    @Test func nothingWantedRemovesEveryNotice() throws {
        // Arrange
        let delivered = [try Self.delivered(.agent, Self.outdated), try Self.delivered(.account(Self.account), Self.stalled)]
        let records = [HealthNoticeRecord(scope: .agent, problem: Self.outdated, state: .shown)]

        // Act
        let plan = HealthNoticePlanner.plan(delivered: delivered, wanted: [], records: records)

        // Assert
        #expect(plan.adds.isEmpty)
        #expect(Set(plan.removals) == Set(delivered.map(\.identifier)))
        #expect(plan.records == [HealthNoticeRecord(scope: .agent, problem: Self.outdated, state: .withdrawn)])
    }
}
