import FabricCore
import FabricStore
@testable import FabricHostKit
import FabricTestHarness
import FabricTestTime

/// The whole settle of a `HostRig` (`RigTime.settle()`): every participant (each member, then the server) settled at
/// one moment, as a fixpoint over participants that each settle on their own.
///
/// One pass settles each participant in turn and reads it; a participant's work can make one checked earlier in the pass
/// busy again (the server's route answers a request into another member's long poll, a member's signal reaches
/// another), so the pass ends the settle only when a fresh reading of every participant equals the one taken right
/// after its own settle in that pass and every one is settled. A pass repeats only when something ran, so a rig with
/// work left settles in a second pass and a quiet one in the first.
///
/// ```swift
/// let passes = try await RigSettle.fixpoint(members.map(RigMemberSettling.init) + [RigServerSettling(time: server.time)], what: "the rig to settle")
/// ```
enum RigSettle {
    /// Settles `participants` in order, pass after pass, until one pass finds every one settled with none moved since
    /// its own settle in that pass; returns how many passes it took. Throws `HarnessFailure.cancelled` naming `what`
    /// when a participant's settle ends because the calling task was cancelled.
    static func fixpoint(_ participants: [any RigSettleParticipant], what: String) async throws(HarnessFailure) -> Int {
        var passes = 0
        while true {
            passes += 1
            var settled: [RigSettleReading] = []
            for participant in participants {
                guard case .reached = await participant.settleAlone() else {
                    throw .cancelled(what: what)
                }
                settled.append(participant.reading)
            }
            let now = participants.map(\.reading)
            if now == settled, now.allSatisfy({ $0.state == .settled }) {
                return passes
            }
        }
    }
}

/// One participant of a rig's whole settle: a member or the server, or a scripted one in the fixpoint's own tests.
protocol RigSettleParticipant: Sendable {
    /// Waits until the participant is settled on its own; `.cancelled` when the calling task was cancelled first.
    func settleAlone() async -> ActivityWaitEnd
    /// What it has done so far and whether it is settled, now.
    var reading: RigSettleReading { get }
}

/// What a participant has done and where it stands: a task that ran since moved the quiescence count, and one still
/// running, or a wait only the participant itself ends, leaves it active.
struct RigSettleReading: Sendable, Equatable {
    /// How many times its busy count fell to zero.
    let quiescences: Int
    /// Whether it is settled now.
    let state: RigParticipantState

    /// `quiescences` and `state` as given.
    init(quiescences: Int, state: RigParticipantState) {
        self.quiescences = quiescences
        self.state = state
    }

    /// The reading of an activity whose settled state is the condition `activity` was read for; an untracked activity
    /// (`nil`) counts nothing and is settled.
    init(_ activity: ActivityReading?) {
        quiescences = activity?.quiescences ?? 0
        state = (activity?.condition ?? .holds) == .holds ? .settled : .active
    }
}

/// Whether a participant is settled.
enum RigParticipantState: Sendable, Equatable {
    /// No task is busy and every wait it is parked at is one only something outside it ends.
    case settled
    /// A task is busy, or a task is parked at a wait the participant ends on its own (a keychain lane).
    case active
}

/// A member in a rig's whole settle: settled as its `settle` line settles it (`HostQuiescence`), but for the waits on an
/// account's `owner.lock`.
///
/// A member blocked in a `flock` for an owner lock waits at `FileLeaseAcquirer.holderWaitSource` whoever holds the
/// lock, and `HostQuiescence` counts that as a wait only another process ends, which is true of a process. Members of
/// one rig are identities of one process, and the lock may be held by another task of the same member (its logout
/// journal against its own ownership attempt), or by no one any more (released, the member's `flock` about to
/// return): no other member ends such a wait, the member goes on by itself. The member counts as settled only while
/// every owner lock it is blocked on is held by another identity (`OwnerLockBook`), and its settle waits for the book
/// to change until then.
struct RigMemberSettling: RigSettleParticipant {
    /// The member's clocks, whose activity counts its tasks.
    let time: ManualTimeSource
    /// Who the member is in lock holder records.
    let identity: ProcessIdentity
    /// The owner locks of the rig's process.
    let book: OwnerLockBook

    /// The settle of `member`.
    init(_ member: RigHost) {
        self.init(time: member.time, identity: member.identity, book: .process)
    }

    /// The settle of a member on `time` that holds and waits for locks as `identity`, read from `book`.
    init(time: ManualTimeSource, identity: ProcessIdentity, book: OwnerLockBook) {
        self.time = time
        self.identity = identity
        self.book = book
    }

    /// Waits until no task of the member is busy, every external wait is one of `HostQuiescence.outsideWaits`, and
    /// every owner lock the member is blocked on is held by another identity.
    func settleAlone() async -> ActivityWaitEnd {
        while true {
            let generation = book.changes.generation
            guard case .reached = await time.activity.quiescent(waitingOnlyOn: HostQuiescence.outsideWaits) else {
                return .cancelled
            }
            if Self.onlyOthersHold(book.waits(of: identity)) {
                return .reached
            }
            await book.changes.wait(since: generation)
            if Task.isCancelled {
                return .cancelled
            }
        }
    }

    /// The member's activity now, read without its labels (`Activity.reading(_:)`): a whole settle reads every member
    /// after each wake. Active while it is blocked on an owner lock no other identity holds.
    var reading: RigSettleReading {
        let activity = RigSettleReading(time.activity.reading(.quiescentWaitingOnlyOn(HostQuiescence.outsideWaits)))
        guard activity.state == .settled, !Self.onlyOthersHold(book.waits(of: identity)) else {
            return activity
        }
        return RigSettleReading(quiescences: activity.quiescences, state: .active)
    }

    /// Whether another identity holds every one of `waits`' locks, so only another member ends them.
    static func onlyOthersHold(_ waits: [OwnerLockWait]) -> Bool {
        waits.allSatisfy { wait in
            if case .other = wait.holder {
                return true
            }
            return false
        }
    }
}

/// The server in a rig's whole settle: settled once its activity (long-poll timers) is quiescent.
struct RigServerSettling: RigSettleParticipant {
    /// The server's clocks.
    let time: ManualTimeSource

    /// Waits until no task of the server is busy; the server's settle is not cancellable, so it always reaches it.
    func settleAlone() async -> ActivityWaitEnd {
        await time.settle()
        return .reached
    }

    /// The server's activity now, read without its labels.
    var reading: RigSettleReading {
        RigSettleReading(time.activity.reading(.quiescent))
    }
}
