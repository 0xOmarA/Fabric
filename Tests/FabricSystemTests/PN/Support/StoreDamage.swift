import FabricCore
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
