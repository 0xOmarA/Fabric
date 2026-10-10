import FabricCore
import FabricNotify
import FabricSync
import FabricTestDoubles
import FabricTestScratchTesting
import Synchronization
import Testing

/// PN 1.2.4's App Nap rule for the poster: each reconciler pass runs under one activity assertion, begun before the
/// pass lists the delivered notifications and ended after it recorded its adds, so the agent is not napped inside it.
@Suite(.scratchDirectory, .scenarioAudit, .timeLimit(.minutes(1)))
struct ReconcilerActivityTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!nap:example.org")

    /// A pass that adds one notification begins one assertion before the add and ends it after; a second pass, with
    /// nothing to add, is held as well.
    @Test func eachPassIsHeldFromBeforeItsAddsUntilAfterThem() async throws {
        // Arrange
        let center = SharedNotificationCenter()
        let activity = CenterActivity(center: center)
        let fixture = try await PosterFixture.make(center: center, activity: activity)
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])

        // Act
        let first = try await fixture.reconciler.pass()
        let second = try await fixture.reconciler.pass()
        await fixture.release()

        // Assert
        #expect(first.added.count == 1)
        #expect(second.added.isEmpty)
        #expect(
            activity.entries == [
                CenterActivity.Entry(moment: .begin, adds: 0), CenterActivity.Entry(moment: .end, adds: 1),
                CenterActivity.Entry(moment: .begin, adds: 1), CenterActivity.Entry(moment: .end, adds: 1),
            ])
    }
}

/// Assertions that log, at each begin and end of a reconciler pass, how many adds the center had seen.
final class CenterActivity: ActivityAssertions {
    /// A begin or an end.
    enum Moment: Sendable, Equatable {
        /// The assertion began.
        case begin
        /// The assertion ended.
        case end
    }

    /// One begin or end.
    struct Entry: Sendable, Equatable {
        /// Which.
        let moment: Moment
        /// The center's adds at that moment; none when the center could not be read.
        let adds: Int?
    }

    /// The center.
    private let center: SharedNotificationCenter
    /// The entries.
    private let log = Mutex<[Entry]>([])

    /// Assertions over `center`.
    init(center: SharedNotificationCenter) {
        self.center = center
    }

    /// The entries so far.
    var entries: [Entry] {
        log.withLock { $0 }
    }

    /// Logs a begin of a reconciler pass.
    func begin(_ work: AssertedWork) -> any HeldActivity {
        record(.begin, work)
        return CenterHold(activity: self, work: work)
    }

    /// Logs a begin or end of `work` when it is a reconciler pass.
    fileprivate func record(_ moment: Moment, _ work: AssertedWork) {
        guard case .reconcilerPass = work else {
            return
        }
        let adds = try? center.state().adds.count
        log.withLock { $0.append(Entry(moment: moment, adds: adds)) }
    }
}

/// An assertion of a `CenterActivity`.
private final class CenterHold: HeldActivity {
    /// The owner.
    private let activity: CenterActivity
    /// The work.
    private let work: AssertedWork

    /// A hold of `work`.
    init(activity: CenterActivity, work: AssertedWork) {
        self.activity = activity
        self.work = work
    }

    /// Logs the end.
    func end() {
        activity.record(.end, work)
    }
}
