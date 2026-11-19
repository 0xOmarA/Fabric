import FabricAppRole
import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricVoIP
import Synchronization
import Testing

/// The rings still open when the app launches (`LaunchRings`) over a stand-in for the account's store and call registry,
/// whose reads fail where a test says: a failed read neither drops a ring that still rings nor ends one in the app.
struct LaunchRingsTests {
    /// A ring open at launch whose invite cannot be read at the first read after the sync is read again at the next
    /// commit, presented then, and followed until the ledger ends it. Before, the failed read dropped it: the system's
    /// notification rang, and the app showed no ring mirror and no Join for the whole call.
    @Test func aRingWhoseInviteCouldNotBeReadIsPresentedAtTheNextCommit() async throws {
        // Arrange
        let ring = try Self.ring()
        let side = ScriptedLaunchRingSide(rings: [[ring], [ring], []], presentations: [.unreadable, .presented])
        let rings = LaunchRings(side: side, feed: side.feed, start: .after(try EventNid(10)), started: .unstamped)

        // Act
        await rings.run()

        // Assert
        #expect(side.presented == [ring.call, ring.call])
        #expect(side.stops == [LaunchRingStop(call: ring.call, atRead: 3)])
    }

    /// The ledger cannot be read once, at the first read after the sync or while a presented ring is followed: the read
    /// ends no ring and drops none, and the next commit reads the ledger again. Before, a failed read was taken for a
    /// ledger with no ring open: the app dropped the launch's rings, or ended a ring mirror whose call still rang.
    @Test(arguments: LedgerFailure.allCases)
    func aLedgerThatCouldNotBeReadEndsAndDropsNoRing(_ failure: LedgerFailure) async throws {
        // Arrange
        let ring = try Self.ring()
        let reads: [[OpenRing]?] = failure == .atTheFirstRead ? [nil, [ring], [ring], []] : [[ring], nil, [ring], []]
        let side = ScriptedLaunchRingSide(rings: reads, presentations: [.presented])
        let rings = LaunchRings(side: side, feed: side.feed, start: .after(try EventNid(10)), started: .unstamped)

        // Act
        await rings.run()

        // Assert
        #expect(side.presented == [ring.call])
        #expect(side.stops == [LaunchRingStop(call: ring.call, atRead: 4)])
    }

    /// The ring of a call whose invite was stored before the intake started.
    static func ring() throws -> OpenRing {
        OpenRing(call: CallKey(room: try RoomId("!launch:fabric.test"), call: try CallID("launch-call")), invite: try EventNid(5))
    }
}

/// Where the ledger read fails.
nonisolated enum LedgerFailure: CaseIterable, Sendable {
    /// The first read after the sync, before any ring is presented.
    case atTheFirstRead
    /// A read while a presented ring is followed.
    case whileFollowed
}

/// A ring the launch rings ended in the app, with the ledger read that ended it.
nonisolated struct LaunchRingStop: Sendable, Equatable {
    /// The call.
    let call: CallKey
    /// The ledger read, counted from 1, after which it ended.
    let atRead: Int
}

/// A stand-in for the launch rings' store and registry. The first sync read publishes the commit that advances it; its ledger reads
/// answer `rings` in turn (nil: the read failed; past the end: no ring open), each publishing a commit on `feed` so the
/// launch rings read again; its presentations answer `presentations` in turn (past the end: not presented).
nonisolated final class ScriptedLaunchRingSide: LaunchRingSide {
    /// The feed the launch rings wait on.
    let feed = ChangeFeed()
    /// The script and what was asked of it.
    private let state: Mutex<State>

    /// The script and what was asked of it.
    struct State: Sendable {
        /// The sync position reads so far.
        var positions = 0
        /// The ledger's answers in turn.
        let rings: [[OpenRing]?]
        /// The ledger reads so far.
        var ringReads = 0
        /// The presentations' answers in turn.
        let presentations: [LaunchRingPresentation]
        /// The calls asked to be presented, in order.
        var presented: [CallKey] = []
        /// The rings ended in the app, in order.
        var stops: [LaunchRingStop] = []
    }

    /// A side answering `rings` and `presentations` in turn.
    init(rings: [[OpenRing]?], presentations: [LaunchRingPresentation]) {
        state = Mutex(State(rings: rings, presentations: presentations))
    }

    /// The calls asked to be presented, in order.
    var presented: [CallKey] {
        state.withLock { $0.presented }
    }

    /// The rings ended in the app, in order.
    var stops: [LaunchRingStop] {
        state.withLock { $0.stops }
    }

    func position() async -> LaunchSyncMark? {
        let read = state.withLock { state in
            state.positions += 1
            return state.positions
        }
        if read == 1 {
            feed.publish(Self.commit)
        }
        return LaunchSyncMark(token: read == 1 ? "before" : "after", epoch: 1, receipt: .unstamped)
    }

    func openRings() async -> [OpenRing]? {
        let answer = state.withLock { state -> [OpenRing]? in
            state.ringReads += 1
            return state.ringReads <= state.rings.count ? state.rings[state.ringReads - 1] : []
        }
        feed.publish(Self.commit)
        return answer
    }

    func present(_ call: CallKey) async -> LaunchRingPresentation {
        state.withLock { state in
            state.presented.append(call)
            return state.presented.count <= state.presentations.count ? state.presentations[state.presented.count - 1] : .notPresented
        }
    }

    func stopRinging(_ call: CallKey) async {
        state.withLock { state in
            state.stops.append(LaunchRingStop(call: call, atRead: state.ringReads))
        }
    }

    /// A commit of another process, which wakes the launch rings.
    static let commit = CommitRecord(commitSeq: try! CommitSeq(900), generation: try! FabricCore.OwnershipGeneration(1), origin: .otherProcess, changes: .everything)
}
