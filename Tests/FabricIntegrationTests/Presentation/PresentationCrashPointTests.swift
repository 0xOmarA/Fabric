import FabricCore
import FabricNotify
import FabricStore
import FabricStrings
import FabricSync
import FabricTestDoubles
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// The poster's kill points of PN 4.3 that PN-S4 and PN-S41 name, each killed in process: the owner or the logout
/// wipe runs in a crash-world incarnation that a `halt` rule kills at the point (docs/TESTING.md rule 5), and what it
/// left in the store and in the root's notification center is what the next owner or the next journal run finds.
@Suite(.scratchDirectory, .scenarioAudit)
struct PresentationCrashPointTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!crash:example.org")
    /// The shared notification center's journal under a root.
    static let centerFile = "notification-center.jsonl"

    /// An owner killed at `notify.afterDecisionBeforeAdd` has added nothing of the committed decision; the next owner
    /// adds it exactly once.
    @Test func killAfterTheDecisionBeforeTheAddLeavesOneAddToTheNextOwner() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "decision-crash")
        let fixture = try await PosterFixture.create(at: root, center: Self.center(in: root))
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$decided", from: Self.bob, "decided")])
        let identifier = try await fixture.identifier(of: try EventId("$decided"), in: Self.room)
        await fixture.release()
        let world = try CrashWorld(root: root)
        let rule = CrashScopeRule(name: "notify.afterDecisionBeforeAdd", match: .every, action: .halt)

        // Act
        let killed = try await world.run(rules: [rule]) { process in
            let owner = try await PosterFixture.adopt(process.incarnation.root, center: Self.center(in: process.incarnation.root))
            process.onEnd { await owner.release() }
            return try await owner.reconciler.pass()
        }
        let addsAfterKill = try Self.center(in: root).state().adds.count
        let next = try await PosterFixture.adopt(root, center: Self.center(in: root))
        let pass = try await next.reconciler.pass()
        let state = try Self.center(in: root).state()
        let row = try await next.row(identifier)

        // Assert
        #expect(killed.end.pointName == "notify.afterDecisionBeforeAdd")
        #expect(addsAfterKill == 0)
        #expect(pass.added.map(\.identifier) == [identifier])
        #expect(state.adds.map(\.request.identifier) == [identifier])
        #expect(state.delivered.map(\.request.identifier) == [identifier])
        #expect(row?.state == .delivered)
        await next.release()
    }

    /// PN-S7 in process: thirty messages arrive while Fabric is offline, the reconnecting live batch shows twenty and a
    /// gap hides ten. The owner presents what the batch decided, commits the gap's work and is killed before its fill
    /// (at `notify.afterGapWorkBeforeFill`) or in the middle of it (at the fill page's commit). The next owner is
    /// assigned the same gap, fills it and runs its passes until they settle: each of the thirty events has exactly
    /// one candidate, all thirty are notified, no gap work remains, and across the kill the center got exactly thirty
    /// adds of thirty identifiers, the twenty of the batch before the kill and the ten of the fill after it, each
    /// alerting (each is `live`, PN 1.3.4: the batch's window is a continuous 10 s and the fill's events are a minute old): no identifier is added twice,
    /// with an alert or without. Each owner prepares its reconciler before it applies anything, as the runtime does.
    @Test(arguments: GapKill.allCases)
    func limitedLiveBatchGapIsPresentedOnceWhereverItsFillIsKilled(kill: GapKill) async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "gap-fill-crash")
        let fixture = try await PosterFixture.create(at: root, center: Self.center(in: root))
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.reconciler.prepare()
        let visible = (1...20).map { PosterEvent.text("$visible\($0)", from: Self.bob, "visible \($0)") }
        let hidden = (1...10).map { PosterEvent.text("$hidden\($0)", from: Self.bob, "hidden \($0)", age: 60_000) }
        try await fixture.limitedSync(Self.room, visible)
        let gap = try #require(try await fixture.gaps(Self.room).first)
        try await fixture.runWorkJob()
        try await fixture.passesUntilQuiet()
        let work = try #require(try await fixture.gapWork().first)
        let addsBeforeKill = try Self.center(in: root).state().adds
        await fixture.release()
        let world = try CrashWorld(root: root)

        // Act
        let killed = try await world.run(rules: [kill.rule]) { process in
            let owner = try await PosterFixture.adopt(process.incarnation.root, center: Self.center(in: process.incarnation.root))
            process.onEnd { await owner.release() }
            _ = try await owner.assignment(work.intent)
            try await owner.closingPage(Self.room, gap: gap, hidden)
        }
        let next = try await PosterFixture.adopt(root, center: Self.center(in: root))
        try await next.reconciler.prepare()
        let assignment = try await next.assignment(work.intent)
        try await next.closingPage(Self.room, gap: gap, hidden)
        try await next.passesUntilQuiet()
        let candidates = try await next.candidates(Self.room)
        var subjects: [EventNid?] = []
        for event in visible + hidden {
            subjects.append(try await next.eventNid(event.id))
        }
        let remaining = try await next.gapWork()
        let adds = try Self.center(in: root).state().adds
        let alerting = adds.filter { $0.request.sound != .none || $0.request.interruption == .active }

        // Assert
        #expect(killed.end.pointName == kill.rule.name)
        #expect(assignment == .assigned(gap: gap, priority: work.priority))
        #expect(candidates.count == 30)
        #expect(subjects.allSatisfy { subject in candidates.filter { $0.event == subject }.count == 1 })
        #expect(candidates.filter { !$0.state.isVisible }.map(\.state) == [])
        #expect(remaining.isEmpty)
        #expect(addsBeforeKill.count == 20)
        #expect(addsBeforeKill.filter { $0.request.content.body.contains("visible") }.count == 20)
        #expect(adds.count == 30)
        #expect(Set(adds.map(\.request.identifier)).count == 30)
        #expect(adds.dropFirst(20).filter { $0.request.content.body.contains("hidden") }.count == 10)
        #expect(alerting.count == 30)
        #expect(Dictionary(grouping: alerting, by: \.request.identifier).values.allSatisfy { $0.count == 1 })
        await next.release()
    }

    /// A journal run killed at `notify.afterNotificationWipeBeforeDelete` has already removed every notification of
    /// the account and kept another account's, so the kill leaves nothing of the account for the deletion to miss.
    @Test func killAfterTheWipeRemovalLeavesNoNotificationOfTheAccount() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "wipe-crash")
        let wiped = [try Self.identifier(PosterFixture.account, event: 1), try Self.identifier(PosterFixture.account, event: 2)]
        let other = try Self.identifier(PosterFixture.otherAccount, event: 3)
        let seed = RecordingPresenter(center: Self.center(in: root), build: BuildStamp(bytes: [1]), label: "seed")
        for identifier in wiped + [other] {
            try await seed.add(Self.request(identifier))
        }
        let world = try CrashWorld(root: root)
        let rule = CrashScopeRule(name: "notify.afterNotificationWipeBeforeDelete", match: .every, action: .halt)

        // Act
        let killed = try await world.run(rules: [rule]) { process in
            let presenter = RecordingPresenter(center: Self.center(in: process.incarnation.root), build: BuildStamp(bytes: [1]), label: "journal")
            return await NotificationWipe(presenter: presenter).removeDelivered(account: PosterFixture.account)
        }
        let state = try Self.center(in: root).state()

        // Assert
        #expect(killed.end.pointName == "notify.afterNotificationWipeBeforeDelete")
        #expect(Set(state.removals) == Set(wiped))
        #expect(state.delivered.map(\.request.identifier) == [other])
    }

    /// A fresh view of the shared notification center under `root` (a successor reads the journal the kill's clone
    /// put in place, never a fold an earlier incarnation's view kept).
    static func center(in root: URL) -> SharedNotificationCenter {
        SharedNotificationCenter(file: root.appending(path: centerFile))
    }

    /// An identifier of `account` for event `event` of room 1.
    static func identifier(_ account: AccountKey, event: Int64) throws -> NotificationIdentifier {
        try NotificationIdentifier.ledger(account: account, storeTag: try StoreTag("a1b2c3d4"), subject: .event(room: try RoomNid(1), event: try EventNid(event)))
    }

    /// A plain message request for `identifier`.
    static func request(_ identifier: NotificationIdentifier) -> PresenterRequest {
        PresenterRequest(
            identifier: identifier, threadIdentifier: "t", category: .message, content: RenderedNotificationText(title: "title", subtitle: nil, body: "body"),
            sound: .none, interruption: .passive, activation: ActivationURL(.healthFix(.agent)), relevance: .other, marker: .plain)
    }
}

/// The point name of a crash-world run's end.
extension CrashRunEnd {
    /// The name of the point whose `halt` killed the incarnation; absent when it survived.
    var pointName: String? {
        switch self {
        case .survived: nil
        case .killed(let boundary): boundary.point.name
        }
    }
}

/// Where PN-S7's owner dies around the gap fill.
enum GapKill: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The fill's intent read its assignment; no page was requested.
    case beforeFill
    /// The fill's page was being committed.
    case midFill

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The `halt` rule that kills the owner there; the page's commit is the incarnation's first store commit.
    var rule: CrashScopeRule {
        switch self {
        case .beforeFill: CrashScopeRule(name: "notify.afterGapWorkBeforeFill", match: .every, action: .halt)
        case .midFill: CrashScopeRule(name: "store.beforeCommit", match: .occurrence(1), action: .halt)
        }
    }
}
