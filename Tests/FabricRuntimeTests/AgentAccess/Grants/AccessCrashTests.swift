import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricWork
import Foundation
import Testing

/// `CrashMatrix` over agent access's writes (docs/TESTING.md rule 5): the registry module with its anchor, and
/// `agent.sqlite`'s request, activity and applied-control rows, killed at every boundary once and again in recovery.
@Suite(.scratchDirectory)
struct AccessCrashTests {
    /// Killed anywhere in an approval, a widening and a step answer, the reader never refuses the grants as unanchored,
    /// and the app's retry of the same writes leaves the widened grant and the answer.
    @Test func grantWritesHoldAtEveryBoundaryKilledOnceAndTwice() async throws {
        // Arrange
        let scenario = GrantWrites()

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, observed in
            var violations: [String] = []
            if observed.unanchoredBeforeRecovery {
                violations.append("the grants read as unanchored before recovery")
            }
            if observed.after != .widened {
                violations.append("after recovery the grant read \(observed.after)")
            }
            if observed.answer != .allowed {
                violations.append("after recovery the answer read \(String(describing: observed.answer))")
            }
            return violations
        }

        // Assert
        #expect(report.findings.map(\.description) == [])
        #expect(report.boundaries.contains { $0.text.hasPrefix("anchor.afterWrite") })
    }

    /// Killed anywhere in recording a request, an activity row and applying Forget All Apps, the forget is all or
    /// nothing (applied means the rows are gone), and its retry applies it once.
    @Test func agentStoreWritesHoldAtEveryBoundaryKilledOnceAndTwice() async throws {
        // Arrange
        let scenario = AgentStoreWrites()

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, observed in
            var violations: [String] = []
            if observed.appliedBefore && observed.rowsBefore > 0 {
                violations.append("the forget was recorded as applied with \(observed.rowsBefore) rows left")
            }
            if !observed.appliedAfter || observed.rowsAfter != 0 {
                violations.append("after recovery applied \(observed.appliedAfter) with \(observed.rowsAfter) rows")
            }
            return violations
        }

        // Assert
        #expect(report.findings.map(\.description) == [])
        #expect(report.boundaries.contains { $0.text.hasPrefix("agentStore.afterWrite") })
    }
}

/// What a grant scenario's recovery saw.
private struct GrantObservation: Sendable {
    /// Whether the reader refused every grant as unanchored before the retry.
    let unanchoredBeforeRecovery: Bool
    /// The grant after the retry.
    let after: GrantState
    /// The step answer after the retry.
    let answer: StepAnswer?
}

/// The grant a recovery reads.
private enum GrantState: Sendable, Equatable {
    /// The widened Read and Send grant.
    case widened
    /// Something else, named.
    case other(String)
}

/// Approves alice under Read Only, widens to Read and Send and records a step answer, with a file-backed anchor under
/// the root; the recovery reads, then retries every write as the app's next attempt would.
private struct GrantWrites: CrashScenario {
    /// The step answered.
    static let step = try! StepID(bytes: Array(repeating: 3, count: 16))

    /// The anchor's named point.
    var namedPoints: [String] { ["anchor.afterWrite"] }

    /// Everything lives under the root.
    var survivingState: CrashSurvivingState { .underTheRoot }

    /// Creates the registry.
    func seed(_ root: URL) async throws {
        _ = try await AgentAccessRegistry.open(FabricPaths(root: root), profile: .host).generation()
    }

    /// The writes.
    func operate(_ process: CrashProcess) async throws {
        let world = try await Self.world(process.incarnation.root)
        try await world.approve(on: [GrantWorld.alice], body: GrantWorld.body(.read, classes: [.read]))
        try await world.approve(on: [GrantWorld.alice], body: GrantWorld.body())
        try await world.writer.record(.allowed, to: Self.step, on: GrantWorld.alice)
    }

    /// Reads, retries the writes, reads again.
    func recover(_ process: CrashProcess) async throws -> GrantObservation {
        let world = try await Self.world(process.incarnation.root)
        let before = await world.grants.current()
        try await world.approve(on: [GrantWorld.alice], body: GrantWorld.body())
        try await world.writer.record(.allowed, to: Self.step, on: GrantWorld.alice)
        await world.grants.noteChanged()
        let after: GrantState
        switch await world.grants.current() {
        case .verified(let set):
            after = set.grant(of: GrantWorld.claude.key, on: GrantWorld.alice)?.body == GrantWorld.body() ? .widened : .other("\(set)")
        case let reading:
            after = .other("\(reading)")
        }
        var unanchored = false
        if case .anchorUnverified = before {
            unanchored = true
        }
        return GrantObservation(
            unanchoredBeforeRecovery: unanchored, after: after, answer: try await world.grants.answer(to: Self.step, on: GrantWorld.alice))
    }

    /// A world over `root` whose anchor is a file under it.
    static func world(_ root: URL) async throws -> GrantWorld {
        let paths = FabricPaths(root: root)
        let registry = try await AgentAccessRegistry.open(paths, profile: .host)
        let anchor = FileAnchor(url: root.appending(path: "anchor.json"))
        let sealing = TestSealing(accounts: [GrantWorld.alice])
        let signals = RecordedSignals()
        return GrantWorld(
            paths: paths, registry: registry, anchor: MemoryGrantAnchor(), sealing: sealing, signals: signals,
            writer: AccessGrantWriter(registry: registry, anchor: anchor, sealing: sealing, signals: signals),
            grants: AgentAccessGrants(registry: registry, anchor: anchor, sealing: sealing, rooms: HiddenRooms(hidden: [])))
    }
}

/// The anchor in one file under the root, replaced atomically; each write reaches the named point after it.
private struct FileAnchor: GrantAnchorWriting {
    /// The file.
    let url: URL

    /// The contents.
    func contents() async throws(GrantAnchorFailure) -> GrantAnchorContents {
        guard let data = try? Data(contentsOf: url) else {
            return .missing
        }
        return GrantAnchorCodec.decode(Array(data))
    }

    /// Stages.
    func stage(_ next: AccessMAC, for account: AccountKey) async throws(GrantAnchorFailure) {
        var entries = await entries()
        entries[account] = GrantAnchorEntry(current: entries[account]?.current, next: next)
        try write(entries)
    }

    /// Promotes.
    func promote(_ account: AccountKey) async throws(GrantAnchorFailure) {
        var entries = await entries()
        guard let next = entries[account]?.next else {
            return
        }
        entries[account] = GrantAnchorEntry(current: next, next: nil)
        try write(entries)
    }

    /// Removes.
    func remove(_ account: AccountKey) async throws(GrantAnchorFailure) {
        var entries = await entries()
        entries[account] = nil
        try write(entries)
    }

    /// Deletes.
    func deleteAll() async throws(GrantAnchorFailure) {
        try? FileManager.default.removeItem(at: url)
    }

    /// The entries now.
    private func entries() async -> [AccountKey: GrantAnchorEntry] {
        guard case .present(let entries)? = try? await contents() else {
            return [:]
        }
        return entries
    }

    /// Replaces the file, then reaches the named point.
    private func write(_ entries: [AccountKey: GrantAnchorEntry]) throws(GrantAnchorFailure) {
        do {
            try Data(GrantAnchorCodec.encode(entries)).write(to: url, options: .atomic)
        } catch {
            throw .keychain(code: -1)
        }
        if CrashPoint("anchor.afterWrite").reach() == .fail {
            throw .unavailable
        }
    }
}

/// What an agent-store scenario's recovery saw.
private struct StoreObservation: Sendable {
    /// Whether the forget was applied before the retry.
    let appliedBefore: Bool
    /// Request and activity rows before the retry.
    let rowsBefore: Int
    /// Whether it was applied after.
    let appliedAfter: Bool
    /// Rows after.
    let rowsAfter: Int
}

/// Records a request and an activity row, then applies Forget All Apps; the recovery reads, then retries the forget.
private struct AgentStoreWrites: CrashScenario {
    /// The forget request.
    static let forget = ControlRequest(
        id: try! ControlRequestID(bytes: Array(repeating: 8, count: 16)), action: .forgetAll(file: AgentFileID(bytes: Array(repeating: 0, count: 16))),
        generation: 1, macs: [:])
    /// The request's fields.
    static let fields = AccessRequestFields(
        identity: GrantWorld.claude, teamName: nil, declaredName: nil, code: RequestCode("K7Q-42F")!, activationHash: Array(repeating: 9, count: 32))

    /// The point after each write.
    var namedPoints: [String] { ["agentStore.afterWrite"] }

    /// Everything lives under the root.
    var survivingState: CrashSurvivingState { .underTheRoot }

    /// Creates `agent.sqlite`.
    func seed(_ root: URL) async throws {
        _ = try await AgentStatusStore.open(FabricPaths(root: root), profile: .host).fileID()
    }

    /// The writes.
    func operate(_ process: CrashProcess) async throws {
        let store = try await AgentStatusStore.open(FabricPaths(root: process.incarnation.root), profile: .host)
        try await store.recordAccessRequest(Self.fields, macs: [:])
        try Self.reach(1)
        _ = try await store.appendActivity(
            ActivityRecord(client: GrantWorld.claude.key, account: GrantWorld.alice, tool: "send_message", outcome: .succeeded, operation: nil, at: nil))
        try Self.reach(2)
        _ = try await store.applyControl(Self.forget, covered: [GrantWorld.alice])
        try Self.reach(3)
    }

    /// Reads, retries the forget, reads again.
    func recover(_ process: CrashProcess) async throws -> StoreObservation {
        let store = try await AgentStatusStore.open(FabricPaths(root: process.incarnation.root), profile: .host)
        let appliedBefore = try await store.controlApplied(Self.forget.id)
        let rowsBefore = try await Self.rows(store)
        _ = try await store.applyControl(Self.forget, covered: [GrantWorld.alice])
        return StoreObservation(
            appliedBefore: appliedBefore, rowsBefore: rowsBefore, appliedAfter: try await store.controlApplied(Self.forget.id),
            rowsAfter: try await Self.rows(store))
    }

    /// Request and activity rows.
    private static func rows(_ store: AgentStatusStore) async throws -> Int {
        try await store.accessRequests().count + store.activity(after: 0, limit: 10).count
    }

    /// The named point after write `index`.
    private static func reach(_ index: Int) throws {
        if CrashPoint("agentStore.afterWrite", index: index).reach() == .fail {
            throw AgentStoreWriteFailure.injected
        }
    }
}

/// A failure the matrix injects.
private enum AgentStoreWriteFailure: Error {
    /// The named point failed.
    case injected
}
