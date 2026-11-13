import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// One row of the agent's activity log as the agent host's `agentActivity` probe reads it (agent access 11): the
/// unsealed columns, the sealed detail left out.
struct ActivityRow: Sendable, Equatable, CustomStringConvertible {
    /// The row's seq.
    let seq: Int64
    /// When, on the account's homeserver clock in milliseconds, `nil` without a reading.
    let at: Int64?
    /// The client's key in hex, `nil` only for the reset row.
    let client: String?
    /// The account's key, `nil` for an account-less row.
    let account: String?
    /// The catalog's tool name, `nil` for an approval event.
    let tool: String?
    /// The stored outcome (`succeeded`, `counted`, `failed:<code>`, `refused:<code>`, `approval:<event>`, ...).
    let outcome: String?
    /// 1, or the aggregated count.
    let count: Int64

    /// The homeserver hour the row counts in, `nil` without a time.
    var hour: Int64? {
        at.map { $0 / 3_600_000 }
    }

    /// The row as a failure shows it.
    var description: String {
        "#\(seq) \(client.map { String($0.prefix(8)) } ?? "-") \(tool ?? "-") \(account ?? "-") \(outcome ?? "?") ×\(count)"
    }
}

extension MCPScenario {
    /// Every row of the agent's activity log, oldest first, read through the serving agent host's `agentActivity` probe.
    func activityRows() async throws -> [ActivityRow] {
        let answer = try await agent.command("probe", ["probe": "agentActivity"])
        return try answer.member("rows").elements().map { row in
            ActivityRow(
                seq: try row.decode(Int64.self, at: "seq"), at: try? row.decode(Int64.self, at: "at"), client: try? row.decode(String.self, at: "client"),
                account: try? row.decode(String.self, at: "account"), tool: try? row.decode(String.self, at: "tool"),
                outcome: try? row.decode(String.self, at: "outcome"), count: try row.decode(Int64.self, at: "count"))
        }
    }

    /// The key (hex) of the client the app approved since `seq`: the one client of the `approval:approved` rows after it,
    /// at whatever access the approval left (`approval:approved:<scope>`; agent access 11's approval events), so a test
    /// names the rows of a client it approved without a probe of its own.
    func approvedClientKey(after seq: Int64) async throws -> String {
        let approved = Set(
            try await activityRows().filter { $0.seq > seq && ($0.outcome == "approval:approved" || $0.outcome?.hasPrefix("approval:approved:") == true) }
                .compactMap(\.client))
        guard approved.count == 1, let key = approved.first else {
            throw ActivityRowsFailure.approvalsAfterMark(approved.sorted())
        }
        return key
    }

    /// The highest seq of the activity log now, 0 when it is empty.
    func activityMark() async throws -> Int64 {
        try await activityRows().map(\.seq).max() ?? 0
    }

    /// Which of `markers` appear anywhere in `agent.sqlite` as it is on disk now, its write-ahead log included, as UTF-8
    /// bytes: what "no marker text in any column" reads (agent access 11, AA-G7's file scan).
    func markersInAgentStore(_ markers: [String]) throws -> [String] {
        let store = FabricPaths(root: rig.root).agentStore
        var files: [[UInt8]] = []
        for suffix in ["", "-wal", "-journal"] {
            let url = URL(filePath: store.path(percentEncoded: false) + suffix, directoryHint: .notDirectory)
            if let data = FileManager.default.contents(atPath: url.path(percentEncoded: false)) {
                files.append(Array(data))
            }
        }
        guard !files.isEmpty else {
            throw ActivityRowsFailure.noAgentStore
        }
        return markers.filter { marker in
            let bytes = Array(marker.utf8)
            return files.contains { file in Self.contains(bytes, in: file) }
        }
    }

    /// Whether `needle` occurs in `haystack`.
    private static func contains(_ needle: [UInt8], in haystack: [UInt8]) -> Bool {
        guard let first = needle.first, needle.count <= haystack.count else {
            return needle.isEmpty
        }
        var index = 0
        while index + needle.count <= haystack.count {
            if haystack[index] == first, haystack[index..<(index + needle.count)].elementsEqual(needle) {
                return true
            }
            index += 1
        }
        return false
    }
}

/// Why the activity log could not be read as a test needs it.
enum ActivityRowsFailure: Error, Equatable {
    /// Not exactly one client was approved after the mark: the clients that were.
    case approvalsAfterMark([String])
    /// `agent.sqlite` is not on the rig's root.
    case noAgentStore
}
