import FabricCore
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// `RecordingPresenter`'s two crash behaviours (docs/TESTING.md "Crash injection", CR-W13-65): the notification
/// center outlives a killed incarnation, so the calls that incarnation makes after its kill never reach it, and a
/// `fail` rule at `center.afterAdd` makes an add the center recorded report a failure. The center here lies outside
/// the world's root, so the clone swap of a kill cannot hide a late call: only the presenter's own drop can.
@Suite(.scratchDirectory)
struct RecordingPresenterCrashTests {
    /// The build every presenter here adds as.
    static let build = BuildStamp(bytes: [7, 1])

    /// An incarnation halted at `center.afterAdd` after its first add: its later add, listing, removal and permission
    /// request leave the center's journal as the kill left it and answer a failure, and an add made outside every
    /// world afterwards lands.
    @Test func callsOfAnIncarnationAfterItsKillNeverReachTheCenterAndACallOutsideEveryWorldLands() async throws {
        // Arrange
        let center = SharedNotificationCenter()
        let presenter = RecordingPresenter(center: center, build: Self.build, label: "app")
        let world = try CrashWorld(root: try TestScratch.newFolder(named: "presenter-world"))
        let halt = CrashScopeRule(name: RecordingPresenter.afterAdd.name, match: .occurrence(1), action: .halt)
        let first = try Self.identifier(1)
        let second = try Self.identifier(2)
        let outside = try Self.identifier(3)

        // Act
        let killed = try await world.run(rules: [halt]) { _ in
            let killingAdd = await Self.answer { () async throws(PresenterFailure) in try await presenter.add(Self.request(first)) }
            let journalAtTheKill = try center.journal()
            let lateAdd = await Self.answer { () async throws(PresenterFailure) in try await presenter.add(Self.request(second)) }
            let lateListing = await Self.answer { () async throws(PresenterFailure) in _ = try await presenter.delivered() }
            await presenter.remove([first])
            let lateRequest = await presenter.requestAuthorization()
            return DeadCalls(
                killingAdd: killingAdd, journalAtTheKill: journalAtTheKill, lateAdd: lateAdd, lateListing: lateListing,
                lateRequest: lateRequest)
        }
        let journalAfterTheRun = try center.journal()
        try await presenter.add(Self.request(outside))
        let state = try center.state()

        // Assert
        let calls = try killed.outcome.get()
        #expect(killed.end == .killed(CrashBoundary(point: RecordingPresenter.afterAdd, occurrence: 1)))
        #expect(calls.killingAdd == .failed(.unavailable(.centerError)))
        #expect(calls.journalAtTheKill.count == 1)
        #expect(journalAfterTheRun == calls.journalAtTheKill)
        #expect(calls.lateAdd == .failed(.unavailable(.centerError)))
        #expect(calls.lateListing == .failed(.unavailable(.centerError)))
        #expect(calls.lateRequest == .failed)
        #expect(state.adds.map(\.request.identifier) == [first, outside])
        #expect(state.delivered.map(\.request.identifier) == [first, outside])
        #expect(state.removals == [])
        #expect(state.requests == 0)
    }

    /// A `fail` rule at `center.afterAdd` makes the add throw `unavailable(.centerError)` although the center
    /// recorded it, and the incarnation lives on.
    @Test func aFailRuleAfterTheCenterRecordedAnAddMakesTheAddReportUnavailable() async throws {
        // Arrange
        let center = SharedNotificationCenter()
        let presenter = RecordingPresenter(center: center, build: Self.build, label: "agent")
        let world = try CrashWorld(root: try TestScratch.newFolder(named: "presenter-world"))
        let fail = CrashScopeRule(name: RecordingPresenter.afterAdd.name, match: .every, action: .fail)
        let identifier = try Self.identifier(1)

        // Act
        let run = try await world.run(rules: [fail]) { _ in
            await Self.answer { () async throws(PresenterFailure) in try await presenter.add(Self.request(identifier)) }
        }
        let state = try center.state()

        // Assert
        #expect(run.end == .survived)
        #expect(run.outcome.get() == .failed(.unavailable(.centerError)))
        #expect(state.adds.map(\.request.identifier) == [identifier])
        #expect(state.adds.map(\.presenter) == ["agent"])
    }

    /// What a presenter call answered: success, or the failure it threw.
    private static func answer(_ call: () async throws(PresenterFailure) -> Void) async -> CallAnswer {
        do throws(PresenterFailure) {
            try await call()
            return .succeeded
        } catch {
            return .failed(error)
        }
    }

    /// The identifier of event `event` of room 1 of one account.
    private static func identifier(_ event: Int64) throws -> NotificationIdentifier {
        try NotificationIdentifier.ledger(
            account: try AccountKey(String(repeating: "c", count: 32)), storeTag: try StoreTag("a1b2c3d4"),
            subject: .event(room: try RoomNid(1), event: try EventNid(event)))
    }

    /// A plain message request for `identifier`.
    private static func request(_ identifier: NotificationIdentifier) -> PresenterRequest {
        PresenterRequest(
            identifier: identifier, threadIdentifier: "t", category: .message,
            content: RenderedNotificationText(title: "title", subtitle: nil, body: "body"), sound: .none, interruption: .passive,
            activation: ActivationURL(.healthFix(.agent)), relevance: .other, marker: .plain)
    }
}

/// What a killed incarnation's presenter calls answered, and the center's journal at the kill.
private struct DeadCalls: Sendable {
    /// The add the kill interrupted, after the center recorded it.
    let killingAdd: CallAnswer
    /// The journal right after the kill.
    let journalAtTheKill: [CenterEntry]
    /// An add after the kill.
    let lateAdd: CallAnswer
    /// A listing after the kill.
    let lateListing: CallAnswer
    /// A permission request after the kill.
    let lateRequest: AuthorizationRequestOutcome
}

/// What one presenter call answered.
private enum CallAnswer: Sendable, Equatable {
    /// It returned.
    case succeeded
    /// It threw this failure.
    case failed(PresenterFailure)
}
