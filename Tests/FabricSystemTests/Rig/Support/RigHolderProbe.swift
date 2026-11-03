@testable import FabricHostKit
import FabricJSON
import FabricRuntime
import FabricStore
import Synchronization

/// The app member's `HolderProbe` in a `HostRig` (backbone 3.3, PN 1.3.3, PN-S34): what `HostHolderProbe` reads from
/// the process table, read from the rig's members instead, since a member's pid is a stand-in no kernel knows.
///
/// | Member with pid `pid` | Answer |
/// |---|---|
/// | none, ended or abandoned | `notRunning` |
/// | paused (`RigHost.pause()`, the rig's `SIGSTOP`) | `unconfirmed`: never signalled, as a stopped process is not |
/// | an agent member | `headlessRole` |
/// | an app member | `uiRole` |
///
/// `terminate(pid:)` is the rig's `SIGTERM`: the member runs its own stop path (`HostMember.terminate()`, the agent's
/// `agentStopBound`), in its own crash world and activity; a paused member gets it when it resumes, as a stopped
/// process takes a pending signal once continued. Every answer is written as the probing member's `holderProbe` event,
/// as `HostHolderProbe` writes it, so a test waits for the probe's answer instead of a fixed time.
///
/// ```
/// ← {"event": "holderProbe", "data": {"pid": 900002, "answer": "unconfirmed", "at": 812}}
/// ```
struct RigHolderProbe: HolderProbe {
    /// The rig's members.
    let directory: RigDirectory
    /// Where the probing member's answers go.
    let output: HostOutput

    /// What member `pid` is, reported as an event.
    func identify(pid: Int32) async -> ProbedProcess {
        let answer = directory.member(pid: pid)?.probedProcess ?? .notRunning
        output.event(
            "holderProbe",
            JSONObject(members: [
                JSONObject.Member(key: "pid", value: .number(JSONNumber(Int64(pid)))),
                JSONObject.Member(key: "answer", value: .string(Self.name(of: answer))),
            ]))
        directory.recordProbe(of: pid, answer: answer)
        return answer
    }

    /// Delivers the rig's `SIGTERM` to member `pid`; nothing for a pid that is no member.
    func terminate(pid: Int32) async {
        directory.recordTermination(of: pid)
        directory.member(pid: pid)?.signalTerminate()
    }

    /// The event's name of an answer.
    private static func name(of answer: ProbedProcess) -> String {
        switch answer {
        case .headlessRole: "headlessRole"
        case .uiRole: "uiRole"
        case .unconfirmed: "unconfirmed"
        case .notRunning: "notRunning"
        }
    }
}

/// The members of one rig by pid, which the probe resolves, and what the probes asked and signalled.
final class RigDirectory: Sendable {
    /// The members and the probe log.
    private let state = Mutex(DirectoryState())

    /// The first stand-in pid: above macOS's largest kernel pid (99,999), so no member's pid is ever a real process's.
    static let firstPid: Int32 = 900_001

    /// An empty directory.
    init() {}

    /// The pid and number of the next member.
    func nextMember() -> RigMemberNumber {
        state.withLock { state in
            defer { state.launched += 1 }
            return RigMemberNumber(number: state.launched + 1, pid: Self.firstPid + Int32(state.launched))
        }
    }

    /// Adds `member`.
    func add(_ member: RigHost) {
        state.withLock { $0.members[member.identity.pid] = member }
    }

    /// The member with pid `pid`.
    func member(pid: Int32) -> RigHost? {
        state.withLock { $0.members[pid] }
    }

    /// Every member launched so far, in launch order.
    var members: [RigHost] {
        state.withLock { state in state.members.values.sorted { $0.identity.pid < $1.identity.pid } }
    }

    /// Records that a probe answered `answer` for `pid`.
    func recordProbe(of pid: Int32, answer: ProbedProcess) {
        state.withLock { $0.probes.append(RigProbeAnswer(pid: pid, answer: answer)) }
    }

    /// Records the rig's `SIGTERM` to `pid`.
    func recordTermination(of pid: Int32) {
        state.withLock { $0.terminations.append(pid) }
    }

    /// Every probe answer so far, in order.
    var probes: [RigProbeAnswer] {
        state.withLock { $0.probes }
    }

    /// Every pid the probes signalled, in order.
    var terminations: [Int32] {
        state.withLock { $0.terminations }
    }

    /// Forgets every member, which ends the cycle between a member and the probes that resolve it.
    func clear() {
        state.withLock { $0.members = [:] }
    }
}

/// A member's place in launch order and its stand-in pid.
struct RigMemberNumber: Sendable, Equatable {
    /// 1 for the first member launched.
    let number: Int
    /// The member's pid.
    let pid: Int32
}

/// One answer of a rig probe.
struct RigProbeAnswer: Sendable, Equatable {
    /// The pid probed.
    let pid: Int32
    /// What it was found to be.
    let answer: ProbedProcess
}

/// What a `RigDirectory` holds.
private struct DirectoryState {
    /// The members by pid.
    var members: [Int32: RigHost] = [:]
    /// How many members were launched.
    var launched = 0
    /// The probe answers.
    var probes: [RigProbeAnswer] = []
    /// The pids signalled.
    var terminations: [Int32] = []
}
