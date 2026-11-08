internal import FabricCore
package import FabricNotify
package import FabricStore
internal import Foundation
internal import os

/// Whether opening `agent.sqlite` recreated it.
package enum AgentFileOpening: Sendable, Equatable {
    /// Opened as it was.
    case opened
    /// Found damaged, renamed aside and recreated empty: the agent rewrites its rows (PN 1.10.2).
    case recreated
}

/// Whether an `agent.sqlite` succeeds a damaged one (agent access 11): its activity log then starts with the one
/// `history_reset` row, written in the transaction that writes the file's identity, so a kill between the recreation
/// and the row cannot lose it. The evidence is the renamed-aside file (`agent.sqlite.corrupt-<n>`, kept, never
/// deleted), which outlives any kill; a file made while one lies beside it (also after the user removed the file by
/// hand) starts with the row too, which is true: its history is gone.
enum AgentFileLineage: Sendable, Equatable {
    /// No damaged predecessor lies beside it.
    case firstFile
    /// It was recreated now, or a damaged predecessor lies renamed aside beside it.
    case succeedsDamagedFile

    /// The lineage of the file at `url`, from the asides beside it.
    static func of(_ url: URL) -> AgentFileLineage {
        let prefix = url.lastPathComponent + ".corrupt-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path(percentEncoded: false))) ?? []
        return names.contains { $0.hasPrefix(prefix) } ? .succeedsDamagedFile : .firstFile
    }
}

/// The identity of one incarnation of `agent.sqlite`: a recreated file has a new one, which resets every UI's
/// consumed activation position (PN 1.8.7).
package struct AgentFileID: Sendable, Hashable {
    /// The 16 bytes.
    package let bytes: [UInt8]

    /// Wraps the bytes a file holds or a control request names (agent access 11 binds clear and forget requests to it).
    package init(bytes: [UInt8]) {
        self.bytes = bytes
    }
}

/// The agent singleton's status row (PN 1.10.2).
package struct AgentStatus: Sendable, Equatable {
    /// The running build.
    package let build: BuildStamp
    /// The build found on disk at the last check.
    package let diskBuild: BuildStamp
    /// The process.
    package let pid: Int32
    /// Sixteen random bytes per process start, which the holder record echoes.
    package let instance: [UInt8]
    /// The phase.
    package let phase: AgentPhaseCode
    /// The permission the agent last read.
    package let authorization: PresenterAuthorization

    /// A status from its parts.
    package init(build: BuildStamp, diskBuild: BuildStamp, pid: Int32, instance: [UInt8], phase: AgentPhaseCode, authorization: PresenterAuthorization) {
        self.build = build
        self.diskBuild = diskBuild
        self.pid = pid
        self.instance = instance
        self.phase = phase
        self.authorization = authorization
    }
}

/// What the app read of the agent's status.
package enum AgentStatusRead: Sendable, Equatable {
    /// No agent has written a status into this file.
    case notReported
    /// The row.
    case reported(AgentStatusRow)
}

/// The status row as read; the phase may be a code a newer build wrote.
package struct AgentStatusRow: Sendable, Equatable, SQLRowDecodable {
    /// The running build.
    package let build: BuildStamp
    /// The build on disk at the last check.
    package let diskBuild: BuildStamp
    /// The process.
    package let pid: Int32
    /// The process instance.
    package let instance: [UInt8]
    /// The phase, or the code of one this build does not know (backbone 3.8: never corruption).
    package let phase: AgentPhaseReading
    /// The permission code as written.
    package let authorization: Int64

    /// Decodes `build_id, disk_build_id, pid, instance_id, phase, authorization`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        build = BuildStamp(bytes: try row.blob(0))
        diskBuild = BuildStamp(bytes: try row.blob(1))
        guard let pid = Int32(exactly: try row.int64(2)) else {
            throw row.failure(2, .outOfRange)
        }
        self.pid = pid
        instance = try row.blob(3)
        let code = try row.int64(4)
        phase = AgentPhaseCode(rawValue: code).map(AgentPhaseReading.known) ?? .unrecognized(code)
        authorization = try row.int64(5)
    }
}

/// `agent_status.phase` (PN 1.2.4 `AgentPhase`, the dormant reason folded in).
package enum AgentPhaseCode: Int64, Sendable, Equatable, CaseIterable {
    /// Taking `agent.lock`.
    case launching = 1
    /// Dormant: background delivery off.
    case dormantUserTurnedOff = 2
    /// Dormant: no initialised account.
    case dormantNoAccounts = 3
    /// Dormant: not the registered copy.
    case dormantNotTheRegisteredCopy = 4
    /// Running: accounts loaded.
    case running = 5
    /// `SIGTERM` received: stopping.
    case stopping = 6
    /// Serving agent access with no ownable account (agent access 2.3): registered, listening, owning nothing.
    /// Appended, so stored codes keep their meaning; an older build reads it as unrecognised.
    case servingNoAccounts = 7
    /// Serving agent access on demand with background delivery off (agent access 2.3, 2.4): an account is owned only
    /// while agent work demands it, and nothing is posted for the ledger.
    case servingOnDemand = 8
}

/// A phase as read: a newer build may write a code this build does not know.
package enum AgentPhaseReading: Sendable, Equatable {
    /// A phase this build knows.
    case known(AgentPhaseCode)
    /// A code a newer build wrote; registration verification never accepts it as running.
    case unrecognized(Int64)
}

/// `agent_account.ownership` (backbone 3.3 `OwnershipState`).
package enum OwnershipCode: Int64, Sendable, Equatable, CaseIterable {
    /// Observing.
    case observing = 1
    /// Acquiring.
    case acquiring = 2
    /// Owning.
    case owning = 3
    /// Yielding.
    case yielding = 4
}

/// An account's crash-loop count (PN 1.10.2).
package enum CatchUpRecord: Sendable, Equatable {
    /// No ownership of this account died before its final segment.
    case none
    /// This many consecutive ownerships died at this position and build.
    case counting(CatchUpCount)
}

/// The persisted count of consecutive ownerships that died at one position and build.
package struct CatchUpCount: Sendable, Equatable {
    /// The store's `SyncPositionDigest` bytes at those ownerships.
    package let position: [UInt8]
    /// The build that owned.
    package let build: BuildStamp
    /// How many.
    package let starts: Int
}

/// An activation request's sequence number.
package struct ActivationSequence: Sendable, Hashable, Comparable {
    /// The value; 0 means before every request.
    package let value: Int64

    /// Before every request.
    package static let start = ActivationSequence(value: 0)

    /// A sequence number.
    package init(value: Int64) {
        self.value = value
    }

    /// Orders by value.
    package static func < (lhs: ActivationSequence, rhs: ActivationSequence) -> Bool { lhs.value < rhs.value }
}

/// One activation request.
package struct ActivationRow: Sendable, Equatable, SQLRowDecodable {
    /// Its sequence number.
    package let seq: ActivationSequence
    /// The URL text.
    package let url: String

    /// Decodes `seq, url`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        seq = ActivationSequence(value: try row.int64(0))
        url = try row.text(1)
    }
}
