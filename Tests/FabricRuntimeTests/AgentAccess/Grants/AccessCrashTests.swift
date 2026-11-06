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
    /// Killed anywhere in an approval, a widening, a step answer, a denial and a removal, the reader never refuses the
    /// grants as unanchored, and the app's retry of the same writes leaves the widened grant, the answer and no row of
    /// the removed client.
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
            if observed.removedClientKept {
                violations.append("after recovery the removed client still had a row")
            }
            return violations
        }

        // Assert
        #expect(report.findings.map(\.description) == [])
        #expect(report.boundaries.contains { $0.text.hasPrefix("anchor.afterWrite") })
    }

    /// Killed anywhere in Clear History… and Forget All Apps… (the control rows, the empty sets staged, the deletion of
    /// every client and the anchor's removal), the reader never refuses the grants as unanchored, and the app's retry
    /// of the forget leaves no client, no grant, no anchor and a forget request at the module's current generation.
    @Test func forgetWritesHoldAtEveryBoundaryKilledOnceAndTwice() async throws {
        // Arrange
        let scenario = ForgetWrites()

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, observed in
            var violations: [String] = []
            if observed.unanchoredBeforeRecovery {
                violations.append("the grants read as unanchored before recovery")
            }
            if observed.clientsAfter != 0 || observed.anchorAfter != .missing {
                violations.append("after recovery \(observed.clientsAfter) clients and the anchor \(observed.anchorAfter)")
            }
            if !observed.forgetIsCurrent {
                violations.append("after recovery the forget request did not name the current generation")
            }
            return violations
        }

        // Assert
        #expect(report.findings.map(\.description) == [])
        #expect(report.boundaries.contains { $0.text.hasPrefix("anchor.afterWrite") })
    }

    /// Killed anywhere in recording, refreshing and re-signing a request, charging a command's quotas together, counting
    /// a read, listing a call, the start's deletion of a departed account's rows and applying Forget All Apps: the
    /// quotas are charged together or not at all, the forget is all or nothing (applied means the rows are gone), and
    /// its retry applies it once.
    @Test func agentStoreWritesHoldAtEveryBoundaryKilledOnceAndTwice() async throws {
        // Arrange
        let scenario = AgentStoreWrites()

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, observed in
            var violations: [String] = []
            if observed.appliedBefore && observed.rowsBefore > 0 {
                violations.append("the forget was recorded as applied with \(observed.rowsBefore) rows left")
            }
            if observed.sendsBefore != observed.conversationsBefore {
                violations.append("one command's quotas read \(observed.sendsBefore) sends and \(observed.conversationsBefore) new conversations")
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

    /// Killed anywhere in the first start after `agent.sqlite` was damaged (its recreation, the `history_reset` row and
    /// a listed call), the file never holds a call's row without the reset row before it, never two reset rows, and
    /// the next start leaves exactly one.
    @Test func historyResetHoldsAtEveryBoundaryKilledOnceAndTwice() async throws {
        // Arrange
        let scenario = ResetWrites()

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, observed in
            var violations: [String] = []
            if observed.othersBefore > 0 && observed.resetsBefore == 0 {
                violations.append("a call's row was kept with no history_reset row")
            }
            if observed.resetsBefore > 1 || observed.resetsAfter != 1 {
                violations.append("history_reset rows read \(observed.resetsBefore) before and \(observed.resetsAfter) after recovery")
            }
            return violations
        }

        // Assert
        #expect(report.findings.map(\.description) == [])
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
    /// Whether the denied, then removed client still has a row after the retry.
    let removedClientKept: Bool
}

/// The grant a recovery reads.
private enum GrantState: Sendable, Equatable {
    /// The widened Read and Send grant.
    case widened
    /// Something else, named.
    case other(String)
}

/// Approves alice under Read Only, widens to Read and Send, records a step answer, denies a second client and removes
/// it, with a file-backed anchor under the root; the recovery reads, then retries every write as the app's next attempt
/// would.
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
        try await world.writer.deny(try world.request(for: GrantWorld.script, verifiedFor: [GrantWorld.alice]))
        try await world.writer.remove(GrantWorld.script.key)
    }

    /// Reads, retries the writes, reads again.
    func recover(_ process: CrashProcess) async throws -> GrantObservation {
        let world = try await Self.world(process.incarnation.root)
        let before = await world.grants.current()
        try await world.approve(on: [GrantWorld.alice], body: GrantWorld.body())
        try await world.writer.record(.allowed, to: Self.step, on: GrantWorld.alice)
        try await world.writer.deny(try world.request(for: GrantWorld.script, verifiedFor: [GrantWorld.alice]))
        try await world.writer.remove(GrantWorld.script.key)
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
        let removedKept = try await world.registry.snapshot().clients.contains { $0.identity.key == GrantWorld.script.key }
        return GrantObservation(
            unanchoredBeforeRecovery: unanchored, after: after, answer: try await world.grants.answer(to: Self.step, on: GrantWorld.alice),
            removedClientKept: removedKept)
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

/// What a forget scenario's recovery saw.
private struct ForgetObservation: Sendable {
    /// Whether the reader refused every grant as unanchored before the retry.
    let unanchoredBeforeRecovery: Bool
    /// Client rows after the retry.
    let clientsAfter: Int
    /// The anchor after the retry.
    let anchorAfter: GrantAnchorContents
    /// Whether the forget request names the module's current generation after the retry.
    let forgetIsCurrent: Bool
}

/// Over alice's approval, asks for Clear History… and then Forget All Apps…; the recovery reads, then retries the forget
/// as the app's next attempt would.
private struct ForgetWrites: CrashScenario {
    /// The `agent.sqlite` file the requests name.
    static let file = AgentFileID(bytes: Array(repeating: 4, count: 16))

    /// The anchor's named point.
    var namedPoints: [String] { ["anchor.afterWrite"] }

    /// Everything lives under the root.
    var survivingState: CrashSurvivingState { .underTheRoot }

    /// Approves alice.
    func seed(_ root: URL) async throws {
        try await GrantWrites.world(root).approve(on: [GrantWorld.alice])
    }

    /// The writes.
    func operate(_ process: CrashProcess) async throws {
        let world = try await GrantWrites.world(process.incarnation.root)
        try await world.writer.clearActivity(of: Self.file, before: 10, accounts: [GrantWorld.alice])
        try await world.writer.forgetAll(of: Self.file, accounts: [GrantWorld.alice])
    }

    /// Reads, retries the forget, reads again.
    func recover(_ process: CrashProcess) async throws -> ForgetObservation {
        let world = try await GrantWrites.world(process.incarnation.root)
        let before = await world.grants.current()
        try await world.writer.forgetAll(of: Self.file, accounts: [GrantWorld.alice])
        let snapshot = try await world.registry.snapshot()
        let forget = try await world.registry.controlRequests().first { request in
            if case .forgetAll = request.action { return true }
            return false
        }
        var unanchored = false
        if case .anchorUnverified = before {
            unanchored = true
        }
        return ForgetObservation(
            unanchoredBeforeRecovery: unanchored, clientsAfter: snapshot.clients.count,
            anchorAfter: try await FileAnchor(url: process.incarnation.root.appending(path: "anchor.json")).contents(),
            forgetIsCurrent: forget?.generation == snapshot.generation)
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

/// What the reset scenario's recovery saw.
private struct ResetObservation: Sendable {
    /// `history_reset` rows before the retry.
    let resetsBefore: Int
    /// Rows of any other kind before the retry.
    let othersBefore: Int
    /// `history_reset` rows after the retry.
    let resetsAfter: Int
}

/// Over a torn `agent.sqlite`, an agent start opens it (recreating it), runs the activity log's start housekeeping
/// (the `history_reset` row) and lists one call; the recovery is the next agent start.
private struct ResetWrites: CrashScenario {
    /// The point after each write.
    var namedPoints: [String] { ["agentStore.afterWrite"] }

    /// Everything lives under the root.
    var survivingState: CrashSurvivingState { .underTheRoot }

    /// A torn file where `agent.sqlite` lives.
    func seed(_ root: URL) async throws {
        let paths = FabricPaths(root: root)
        try FileManager.default.createDirectory(at: paths.agentStore.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x5A, count: 8_192).write(to: paths.agentStore)
    }

    /// The first start after the damage.
    func operate(_ process: CrashProcess) async throws {
        let store = try await AgentStatusStore.open(FabricPaths(root: process.incarnation.root), profile: .host)
        try await store.startActivityLog(registered: [GrantWorld.alice])
        if CrashPoint("agentStore.afterWrite", index: 1).reach() == .fail {
            throw AgentStoreWriteFailure.injected
        }
        _ = try await store.appendActivity(
            ActivityRecord(client: GrantWorld.claude.key, account: GrantWorld.alice, tool: "send_message", outcome: .succeeded, operation: nil, at: nil))
    }

    /// The next start.
    func recover(_ process: CrashProcess) async throws -> ResetObservation {
        let store = try await AgentStatusStore.open(FabricPaths(root: process.incarnation.root), profile: .host)
        let before = try await store.activity(after: 0, limit: 10)
        try await store.startActivityLog(registered: [GrantWorld.alice])
        let after = try await store.activity(after: 0, limit: 10)
        return ResetObservation(
            resetsBefore: before.filter { $0.outcome == .historyReset }.count, othersBefore: before.filter { $0.outcome != .historyReset }.count,
            resetsAfter: after.filter { $0.outcome == .historyReset }.count)
    }
}

/// What an agent-store scenario's recovery saw.
private struct StoreObservation: Sendable {
    /// Whether the forget was applied before the retry.
    let appliedBefore: Bool
    /// Request and activity rows before the retry.
    let rowsBefore: Int
    /// The day's sends charged before the retry.
    let sendsBefore: Int64
    /// The day's new conversations charged before the retry.
    let conversationsBefore: Int64
    /// Whether it was applied after.
    let appliedAfter: Bool
    /// Rows after.
    let rowsAfter: Int
}

/// Over a seeded row of bob, records a request, refreshes and re-signs it, charges one command's quotas together,
/// counts a read, lists a call, deletes the rows of the departed bob as an agent start does, then applies Forget All
/// Apps; the recovery reads, then retries the forget.
private struct AgentStoreWrites: CrashScenario {
    /// The forget request's id.
    static let forgetID = try! ControlRequestID(bytes: Array(repeating: 8, count: 16))
    /// The request's fields.
    static let fields = AccessRequestFields(
        identity: GrantWorld.claude, teamName: nil, declaredName: nil, code: RequestCode("K7Q-42F")!, activationHash: Array(repeating: 9, count: 32))
    /// A homeserver instant.
    static let noon = ServerInstant(milliseconds: 20_000 * 86_400_000 + 43_200_000)

    /// The point after each write.
    var namedPoints: [String] { ["agentStore.afterWrite"] }

    /// Everything lives under the root.
    var survivingState: CrashSurvivingState { .underTheRoot }

    /// Creates `agent.sqlite` with its file id and one row of bob.
    func seed(_ root: URL) async throws {
        let store = try await AgentStatusStore.open(FabricPaths(root: root), profile: .host)
        _ = try await store.fileID()
        _ = try await store.appendActivity(Self.row(GrantWorld.bob))
    }

    /// The writes.
    func operate(_ process: CrashProcess) async throws {
        let store = try await AgentStatusStore.open(FabricPaths(root: process.incarnation.root), profile: .host)
        let keys = [AccessKeyring(account: GrantWorld.alice, source: TestSealing(accounts: [GrantWorld.alice]))]
        try await store.recordAccessRequest(Self.fields, macs: [:])
        try Self.reach(1)
        _ = try await store.touchAccessRequest(GrantWorld.claude.key)
        try Self.reach(2)
        try await store.replaceAccessRequests(with: [StoredAccessRequest(fields: Self.fields, macs: Self.fields.macs(under: keys))])
        try Self.reach(3)
        _ = try await store.chargeAccessQuotas([Self.charge(.sends, limit: 1_000), Self.charge(.newConversations, limit: 10)])
        try Self.reach(4)
        let counted = ActivityRecord(client: GrantWorld.claude.key, account: GrantWorld.alice, tool: "read_messages", outcome: .counted, operation: nil, at: Self.noon)
        try await store.countActivity(counted, aggregate: ActivityAggregate(counted, conversation: "aa")) { seq throws(StoreFailure) in
            try keys[0].seal(Array("!room:example.org".utf8), column: .activityDetail, rowKey: Array(String(seq).utf8))
        }
        try Self.reach(5)
        _ = try await store.appendActivity(Self.row(GrantWorld.alice))
        try Self.reach(6)
        try await store.startActivityLog(registered: [GrantWorld.alice])
        try Self.reach(7)
        _ = try await store.applyControl(try await Self.forget(store), covered: [GrantWorld.alice], accountless: true)
        try Self.reach(8)
    }

    /// Reads, retries the forget, reads again.
    func recover(_ process: CrashProcess) async throws -> StoreObservation {
        let store = try await AgentStatusStore.open(FabricPaths(root: process.incarnation.root), profile: .host)
        let appliedBefore = try await store.controlApplied(Self.forgetID)
        let rowsBefore = try await Self.rows(store)
        let sends = try await store.accessQuotaUse(client: GrantWorld.claude.key, account: GrantWorld.alice, quota: .sends, at: Self.noon)
        let conversations = try await store.accessQuotaUse(client: GrantWorld.claude.key, account: GrantWorld.alice, quota: .newConversations, at: Self.noon)
        _ = try await store.applyControl(try await Self.forget(store), covered: [GrantWorld.alice], accountless: true)
        return StoreObservation(
            appliedBefore: appliedBefore, rowsBefore: rowsBefore, sendsBefore: sends, conversationsBefore: conversations,
            appliedAfter: try await store.controlApplied(Self.forgetID), rowsAfter: try await Self.rows(store))
    }

    /// The forget request, naming `store`'s file.
    private static func forget(_ store: AgentStatusStore) async throws -> ControlRequest {
        ControlRequest(id: forgetID, action: .forgetAll(file: try await store.fileID()), generation: 1, macs: [:])
    }

    /// A listed row of `account`.
    private static func row(_ account: AccountKey) -> ActivityRecord {
        ActivityRecord(client: GrantWorld.claude.key, account: account, tool: "send_message", outcome: .succeeded, operation: nil, at: noon)
    }

    /// One use of `quota`.
    private static func charge(_ quota: DailyQuota, limit: Int64) -> QuotaCharge {
        QuotaCharge(client: GrantWorld.claude.key, account: GrantWorld.alice, quota: quota, amount: 1, limit: limit, at: noon)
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
