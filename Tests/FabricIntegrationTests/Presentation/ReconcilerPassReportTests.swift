import FabricCore
import FabricNotify
import FabricTestScratchTesting
import Synchronization
import Testing

/// PN 4.4's "reconciler passes": every pass the reconciler ends is told to the parts' pass observer, with its kind, how
/// it ended and what it added and recorded, so the test host can write it as an event that system tests wait for.
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct ReconcilerPassReportTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!passes:example.org")

    /// A pass that adds one notification, a pass with nothing to add and the yielding owner's last pass are each told
    /// once, in order, for the fixture's account, with what each added and recorded.
    @Test func everyEndedPassIsToldWithItsKindAndWork() async throws {
        // Arrange
        let observer = RecordingPassObserver()
        let fixture = try await PosterFixture.make(passes: observer)
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$p1", from: Self.bob, "first")])

        // Act
        try await fixture.reconciler.pass()
        try await fixture.reconciler.pass()
        await fixture.reconciler.finalPass()
        await fixture.release()

        // Assert
        #expect(observer.accounts == [PosterFixture.account, PosterFixture.account, PosterFixture.account])
        #expect(
            observer.reports == [
                ReconcilerPassReport(kind: .regular, ending: .completed, added: 1, recorded: 1),
                ReconcilerPassReport(kind: .regular, ending: .completed, added: 0, recorded: 0),
                ReconcilerPassReport(kind: .last, ending: .completed, added: 0, recorded: 0),
            ])
    }
}

/// A pass observer that records what it is told.
final class RecordingPassObserver: ReconcilerPassObserver {
    /// The reports and their accounts, in order.
    private let told = Mutex<[ToldPass]>([])

    /// Nothing told yet.
    init() {}

    /// The reports so far.
    var reports: [ReconcilerPassReport] {
        told.withLock { $0.map(\.report) }
    }

    /// The accounts of the reports so far.
    var accounts: [AccountKey] {
        told.withLock { $0.map(\.account) }
    }

    /// Records the pass.
    func passEnded(_ pass: ReconcilerPassReport, account: AccountKey) async {
        told.withLock { $0.append(ToldPass(report: pass, account: account)) }
    }
}

/// One pass the observer was told about.
struct ToldPass: Sendable {
    /// The report.
    let report: ReconcilerPassReport
    /// The account.
    let account: AccountKey
}
