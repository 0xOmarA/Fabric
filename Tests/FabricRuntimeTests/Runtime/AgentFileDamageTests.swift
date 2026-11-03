import FabricAccount
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// PN-S42's `agent.sqlite` damage cases in process (PN 1.8.7, 1.10.2, 1.10.3; BB-A29): the agent showed the
/// `storageUnavailable(full)` notice of an account and a UI consumed a click it relayed; then the file is damaged
/// while no agent runs, and the next agent opens it as the damage says, never touches, re-adds or loses the shown
/// notice, and relays its next click at a position newer than the one the UI holds. Each agent incarnation is the
/// production `AgentStatusStore` and `HealthNoticer` over the same data root, presenter and registry; nothing here
/// waits on the time.
@Suite(.scratchDirectory)
struct AgentFileDamageTests {
    /// `torn`: the header and second page of the file and its log are flipped, so the next agent renames it aside and
    /// recreates it with a new identity; the UI outlives that and keeps its consumed position, which the new file's
    /// first request is newer than. `rolledBack`: the file and its log are put back as they were before the last agent
    /// ran (well formed, the same identity, lacking that agent's rows), so it opens as it is; the power cut that rolls a
    /// file back ends every UI, so the next request is newer than the nothing a UI holds then. Either way the notice the
    /// first agent showed stays delivered, alerting once, and no later pass adds or removes it.
    @Test(arguments: [AgentFileDamage.torn, .rolledBack])
    func aDamagedAgentFileOpensAsItsDamageSaysAndTheShownNoticeStaysDeliveredOnce(_ damage: AgentFileDamage) async throws {
        // Arrange
        let time = ManualTimeSource()
        let center = NoticeCenter()
        let unit = try await RuntimeUnit.make(role: .agent, presenting: .given(center), time: time.timeSource)
        let account = try await unit.signIn()
        await unit.environment.board.report(.problem(.storageUnavailable(.full)), from: .ownership, account: account.key)
        let identifier = try NotificationIdentifier.health(.account(account.key))
        let copy = try TestScratch.newFolder(named: "agent-copy")
        let consumed = try await Self.earlierAgents(of: unit, presentingTo: center, notice: identifier, keepingACopyIn: copy)
        let uiPosition = damage.positionAfterDamage(consumed)

        // Act
        try damage.apply(in: unit.paths, rollingBackTo: copy)
        let reopened = try await AgentStatusStore.open(unit.paths, profile: .host)
        let noticer = NoticeRig.noticer(unit: unit, center: center, store: reopened)
        let passes = [await noticer.pass(), await noticer.pass()]
        let relayed = try await AgentFilePosition.relay(through: reopened)

        // Assert
        #expect(reopened.opening == damage.expectedOpening)
        #expect((relayed.file == consumed.file) == damage.keepsFileIdentity)
        #expect(passes.allSatisfy { $0.added.isEmpty && $0.removed.isEmpty })
        let adds = await center.adds
        #expect(adds.map(\.identifier) == [identifier])
        #expect(adds.map(\.sound) == [.standard])
        #expect(await center.removals.isEmpty)
        #expect(await center.deliveredIdentifiers == [identifier.rawValue])
        let shown = HealthNoticeRecord(scope: .account(account.key), problem: try HealthProblemCode("storageUnavailable.full"), state: .shown)
        #expect(try await reopened.healthNoticeRecords() == [shown])
        #expect(uiPosition.isOlder(than: relayed))
    }

    /// Two agents over `unit`'s data root, each with its own `agent.sqlite` connection, closed when it returns: the
    /// first shows the notice `notice` (one alerting add, recorded shown) and relays a click the UI consumes, and a copy
    /// of its file is kept in `folder` once it ended, for a rollback; the second relays a later click, whose row a
    /// rollback loses. Returns the consumed position.
    private static func earlierAgents(
        of unit: RuntimeUnit, presentingTo center: NoticeCenter, notice: NotificationIdentifier, keepingACopyIn folder: URL
    ) async throws -> AgentFilePosition {
        let consumed = try await firstAgent(of: unit, presentingTo: center, notice: notice)
        try AgentFileDamage.keep(in: unit.paths, at: folder)
        try await secondAgent(of: unit)
        return consumed
    }

    /// The first agent: shows the notice and relays the click the UI consumes; its connection closes on return.
    private static func firstAgent(of unit: RuntimeUnit, presentingTo center: NoticeCenter, notice: NotificationIdentifier) async throws -> AgentFilePosition {
        let store = try await AgentStatusStore.open(unit.paths, profile: .host)
        let shown = await NoticeRig.noticer(unit: unit, center: center, store: store).pass()
        guard shown.added == [notice] else {
            throw AgentFileDamageFailure.noticeNotShown
        }
        return try await AgentFilePosition.relay(through: store)
    }

    /// The second agent: relays one more click; its connection closes on return.
    private static func secondAgent(of unit: RuntimeUnit) async throws {
        let store = try await AgentStatusStore.open(unit.paths, profile: .host)
        _ = try await AgentFilePosition.relay(through: store)
    }
}

/// How the test damages `agent.sqlite` while no agent runs (PN 1.10.2).
enum AgentFileDamage: String, Sendable, CustomTestStringConvertible {
    /// Bytes of the file and of its write-ahead log flipped: the header and second page of each, as a torn write leaves
    /// them.
    case torn
    /// The file and its log put back as they were before the last agent ran: an older but well-formed file.
    case rolledBack

    /// The files of `agent.sqlite`.
    static let names = ["agent.sqlite", "agent.sqlite-wal", "agent.sqlite-shm"]

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// How the next agent opens the file: a torn file is renamed aside and recreated, a rolled-back one opens.
    var expectedOpening: AgentFileOpening {
        switch self {
        case .torn: .recreated
        case .rolledBack: .opened
        }
    }

    /// Whether the file keeps its identity (`agent_file.file_id`).
    var keepsFileIdentity: Bool {
        switch self {
        case .torn: false
        case .rolledBack: true
        }
    }

    /// The position a UI holds when the agent next relays a click, given the one it consumed before the damage: a UI
    /// outlives the recreation of a torn file, but the power cut that rolls a file back ends every UI process and its
    /// in-memory position (PN 1.10.2).
    func positionAfterDamage(_ consumed: AgentFilePosition) -> UIPosition {
        switch self {
        case .torn: .consumed(consumed)
        case .rolledBack: .none
        }
    }

    /// Copies the files of `agent.sqlite` under `paths` into `folder`, for a later rollback.
    static func keep(in paths: FabricPaths, at folder: URL) throws {
        for name in names {
            let file = paths.root.appending(path: name, directoryHint: .notDirectory)
            if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                try FileManager.default.copyItem(at: file, to: folder.appending(path: name, directoryHint: .notDirectory))
            }
        }
    }

    /// Applies the damage to the files under `paths`; `folder` holds the copy a rollback returns to.
    func apply(in paths: FabricPaths, rollingBackTo folder: URL) throws {
        switch self {
        case .torn:
            for name in ["agent.sqlite", "agent.sqlite-wal"] {
                try Self.flip(paths.root.appending(path: name, directoryHint: .notDirectory))
            }
        case .rolledBack:
            for name in Self.names {
                let file = paths.root.appending(path: name, directoryHint: .notDirectory)
                if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                    try FileManager.default.removeItem(at: file)
                }
                let kept = folder.appending(path: name, directoryHint: .notDirectory)
                if FileManager.default.fileExists(atPath: kept.path(percentEncoded: false)) {
                    try FileManager.default.copyItem(at: kept, to: file)
                }
            }
        }
    }

    /// Inverts the first 100 bytes and the 100 bytes at 4096 of `file`, when it is that long.
    private static func flip(_ file: URL) throws {
        var bytes = [UInt8](try Data(contentsOf: file))
        for range in [0..<100, 4_096..<4_196] where range.upperBound <= bytes.count {
            for index in range {
                bytes[index] = ~bytes[index]
            }
        }
        try Data(bytes).write(to: file)
    }
}

/// Where one relayed click lies: the identity of the file that holds it and its sequence number (PN 1.8.7).
struct AgentFilePosition: Sendable, Equatable {
    /// `agent_file.file_id`.
    let file: AgentFileID
    /// `activation_request.seq`.
    let seq: ActivationSequence

    /// Relays one click through `store`, as the agent's relay appends it, and returns where it lies.
    static func relay(through store: AgentStatusStore) async throws -> AgentFilePosition {
        let file = try await store.fileID()
        let seq = try await store.appendActivation(ActivationURL(.healthFix(.agent)))
        return AgentFilePosition(file: file, seq: seq)
    }
}

/// The consumed position a UI keeps in memory (PN 1.8.7 step 4).
enum UIPosition: Sendable, Equatable {
    /// None: every request is newer.
    case none
    /// The UI consumed this request.
    case consumed(AgentFilePosition)

    /// Whether `request` is newer than this position, so the UI opens it: any request of another file, or a later
    /// request of the same file.
    func isOlder(than request: AgentFilePosition) -> Bool {
        switch self {
        case .none: true
        case .consumed(let position): position.file != request.file || position.seq < request.seq
        }
    }
}

/// Why the first agent's run did not leave what the test damages.
enum AgentFileDamageFailure: Error {
    /// The first pass did not show the notice.
    case noticeNotShown
}
