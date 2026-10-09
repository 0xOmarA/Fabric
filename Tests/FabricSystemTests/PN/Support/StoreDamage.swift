import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import Foundation
import Testing

/// How PN-S42 damages `agent.sqlite` while no host runs (PN 1.10.2; BB-A29's store-damage helper).
enum AgentFileDamage: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// Bytes of the file and of its write-ahead log flipped: the header and second page of each, as a torn write
    /// leaves them (a log restarted over unflushed pages leaves a torn log header).
    case torn
    /// The file and its log put back as they were before the last host ran: what a write-ahead log restarted over pages
    /// the drive never flushed leaves, an older but well-formed file that lacks the last host's rows.
    case rolledBack

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// How the next host must report opening the file (`ready`'s `agentStatus`): a torn file is renamed aside and
    /// recreated, a rolled-back one opens and its rows are written again.
    var expectedOpening: String {
        switch self {
        case .torn: "recreated"
        case .rolledBack: "opened"
        }
    }

    /// Whether the file keeps its identity (`agent_file.file_id`): a rolled-back file is the same file, older; a torn
    /// one is replaced by a new file with a new identity.
    var keepsFileIdentity: Bool {
        switch self {
        case .torn: false
        case .rolledBack: true
        }
    }

    /// The position a UI holds when the agent next appends a request, given the one it consumed before the damage: a
    /// UI outlives the recreation of a corrupt file, but the power cut that rolls a file back ends every UI process and
    /// its in-memory position (PN 1.10.2).
    func positionAfterDamage(_ consumed: RequestPosition) -> UIPosition {
        switch self {
        case .torn: .consumed(consumed)
        case .rolledBack: .none
        }
    }

    /// The files of `agent.sqlite` this damage works on.
    static let names = ["agent.sqlite", "agent.sqlite-wal", "agent.sqlite-shm"]

    /// Keeps a copy of the files as they are now (call it while no host runs), for a later `.rolledBack`.
    func keep(in root: URL, at folder: URL) throws -> AgentFileCopy {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var kept: [String] = []
        for name in Self.names where FileManager.default.fileExists(atPath: root.appending(path: name).path(percentEncoded: false)) {
            try FileManager.default.copyItem(at: root.appending(path: name, directoryHint: .notDirectory), to: folder.appending(path: name, directoryHint: .notDirectory))
            kept.append(name)
        }
        return AgentFileCopy(folder: folder, names: kept)
    }

    /// Applies the damage to the files in `root` (no host may run); `copy` is the state a rollback returns to.
    func apply(in root: URL, rollingBackTo copy: AgentFileCopy) throws {
        switch self {
        case .torn:
            try StoreFiles.flip(["agent.sqlite", "agent.sqlite-wal"], in: root)
        case .rolledBack:
            for name in Self.names {
                let file = root.appending(path: name, directoryHint: .notDirectory)
                if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                    try FileManager.default.removeItem(at: file)
                }
                if copy.names.contains(name) {
                    try FileManager.default.copyItem(at: copy.folder.appending(path: name, directoryHint: .notDirectory), to: file)
                }
            }
        }
    }
}

/// The rows of `agent.sqlite` PN-S42 inspects, read by the system's `sqlite3` opened read-only (a counterpart that
/// shares no code with Fabric), so a running agent is undisturbed.
struct AgentFileRows: Sendable {
    /// The file.
    let file: URL

    /// The `agent.sqlite` of the data root `root`.
    init(root: URL) {
        file = root.appending(path: "agent.sqlite", directoryHint: .notDirectory)
    }

    /// The `health_notice` row of `identifier`, `nil` when there is none.
    func notice(_ identifier: NotificationIdentifier) throws -> NoticeRow? {
        let lines = try DatabaseWriteLock.values(
            of: "SELECT problem || '|' || shown FROM health_notice WHERE identifier = '\(identifier.rawValue)'", in: file)
        guard let line = lines.last else {
            return nil
        }
        let fields = line.split(separator: "|").map(String.init)
        guard fields.count == 2, let shown = Int64(fields[1]) else {
            throw HarnessFailure.malformed(what: "a health_notice row", reason: line)
        }
        return NoticeRow(problem: fields[0], shown: shown)
    }

    /// Where the request row `seq` lies: the file's identity with the sequence number; throws when the file holds no
    /// such row.
    func position(of seq: Int64) throws -> RequestPosition {
        guard try DatabaseWriteLock.values(of: "SELECT seq FROM activation_request WHERE seq = \(seq)", in: file) == ["\(seq)"] else {
            throw HarnessFailure.malformed(what: "activation_request", reason: "no row \(seq) in \(file.lastPathComponent)")
        }
        guard let identity = try DatabaseWriteLock.values(of: "SELECT hex(file_id) FROM agent_file WHERE id = 1", in: file).last else {
            throw HarnessFailure.malformed(what: "agent_file", reason: "no file identity in \(file.lastPathComponent)")
        }
        return RequestPosition(file: identity, seq: seq)
    }
}

/// One `health_notice` row: the problem last shown and its `shown` code (1 shown, 2 withdrawn, 3 set aside).
struct NoticeRow: Sendable, Equatable {
    /// The problem code.
    let problem: String
    /// The `shown` code.
    let shown: Int64
}

/// An activation request row: the identity of the file that holds it and its sequence number (PN 1.8.7).
struct RequestPosition: Sendable, Equatable {
    /// `agent_file.file_id`, in hex.
    let file: String
    /// `activation_request.seq`.
    let seq: Int64
}

/// The consumed position a UI keeps in memory (PN 1.8.7 step 4), as the test models it.
enum UIPosition: Sendable, Equatable {
    /// None: every row is newer.
    case none
    /// The UI consumed this row.
    case consumed(RequestPosition)

    /// Whether `request` is newer than this position, so the UI opens it: any row of another file, or a later row of
    /// the same file.
    func isOlder(than request: RequestPosition) -> Bool {
        switch self {
        case .none: true
        case .consumed(let position): position.file != request.file || request.seq > position.seq
        }
    }
}

extension SystemHost {
    /// Hands a click on `add` to this agent, which relays it (PN 1.8.7); returns the request's sequence number the
    /// relayed launch names.
    @discardableResult
    func relayClick(on add: CenterAdd) async throws -> Int64 {
        let earlier = channel.events(named: "launch").count
        try await respond(to: add, action: "defaultClick")
        return try await eventuallyFinds("the relayed launch", timeout: .seconds(30), interval: .milliseconds(50)) {
            try channel.events(named: "launch").dropFirst(earlier).first.map { try $0.data.decode(Int64.self, at: "activation") }
        }
    }
}

extension CenterEntry {
    /// Whether this entry adds or removes `identifier`.
    func concerns(_ identifier: NotificationIdentifier) -> Bool {
        switch self {
        case .add(let request, _, _): request.identifier == identifier
        case .remove(let identifiers, _): identifiers.contains(identifier)
        case .dismiss, .authorization, .request: false
        }
    }
}

/// A copy of `agent.sqlite`'s files.
struct AgentFileCopy: Sendable {
    /// Where the copy lies.
    let folder: URL
    /// The files that existed and were copied.
    let names: [String]
}

/// Byte damage of a closed SQLite database and its write-ahead log.
enum StoreFiles {
    /// The ranges flipped: the header and the second page, so the main file is no database and the log's frames
    /// cannot stand in for it.
    static let ranges = [0..<100, 4_096..<4_196]

    /// Flips `ranges` of each of `names` that exists in `directory`; flipping twice restores the bytes.
    static func flip(_ names: [String], in directory: URL) throws {
        for name in names {
            let file = directory.appending(path: name, directoryHint: .notDirectory)
            if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                try RootFiles.flipBytes(of: file, in: ranges)
            }
        }
    }
}
