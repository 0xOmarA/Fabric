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
    /// Killed anywhere in an approval under Read Only and its widening to Read and Send, the reader never refuses the
    /// grants as unanchored, and the app's retry of the widening leaves the widened grant.
    @Test func approvalAndWideningHoldAtEveryBoundaryKilledOnceAndTwice() async throws {
        // Arrange
        let scenario = ApprovalAndWidening()

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, observed in
            var violations: [String] = []
            if observed.unanchoredBeforeRecovery {
                violations.append("the grants read as unanchored before recovery")
            }
            if observed.after != .widened {
                violations.append("after recovery the grant read \(observed.after)")
            }
            return violations
        }

        // Assert
        #expect(report.findings.map(\.description) == [])
        #expect(report.boundaries.contains { $0.text.hasPrefix("anchor.afterWrite") })
    }

    /// Killed anywhere in a step answer, a denial of a second client and its removal, over alice's widened grant, the
    /// reader never refuses the grants as unanchored, and the app's retry of the three writes leaves the answer, no row
    /// of the removed client and alice still widened.
    @Test func answerDenialAndRemovalHoldAtEveryBoundaryKilledOnceAndTwice() async throws {
        // Arrange
        let scenario = AnswerDenialAndRemoval()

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
        #expect(!report.boundaries.isEmpty)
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

    /// Killed anywhere in an upload charge, the refund of a command's two quotas and one write of a refused client's
    /// counts: the charge reads its amount or nothing, the refund reads applied to both quotas or to neither, the
    /// batch's counts read added to both rows or to neither, and the retry of what did not land leaves every write
    /// applied once.
    @Test func quotaAndRefusalCountWritesHoldAtEveryBoundaryKilledOnceAndTwice() async throws {
        // Arrange
        let scenario = QuotaAndCountWrites()

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, observed in
            var violations: [String] = []
            if ![QuotaAndCountWrites.uploadBefore, QuotaAndCountWrites.uploadAfter].contains(observed.before.upload) {
                violations.append("the upload charge read \(observed.before.upload) bytes")
            }
            if ![QuotaAndCountWrites.quotasBefore, QuotaAndCountWrites.quotasAfter].contains(observed.before.quotas) {
                violations.append("the refund read \(observed.before.quotas)")
            }
            if ![QuotaAndCountWrites.refusalsBefore, QuotaAndCountWrites.refusalsAfter].contains(observed.before.refusals) {
                violations.append("the refusal counts read \(observed.before.refusals)")
            }
            let expected = QuotaAndCountReading(
                upload: QuotaAndCountWrites.uploadAfter, quotas: QuotaAndCountWrites.quotasAfter, refusals: QuotaAndCountWrites.refusalsAfter)
            if observed.after != expected {
                violations.append("after recovery \(observed.after)")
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

/// What the approval scenario's recovery saw.
private struct WideningObservation: Sendable {
    /// Whether the reader refused every grant as unanchored before the retry.
    let unanchoredBeforeRecovery: Bool
    /// The grant after the retry.
    let after: GrantState
}

/// What the answer, denial and removal scenario's recovery saw.
private struct DecisionObservation: Sendable {
    /// Whether the reader refused every grant as unanchored before the retry.
    let unanchoredBeforeRecovery: Bool
    /// Alice's grant after the retry.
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

/// Approves alice under Read Only, then widens her to Read and Send, with a file-backed anchor under the root; the
/// recovery reads, then retries the widening as the app's next attempt would.
private struct ApprovalAndWidening: CrashScenario {
    /// The anchor's named point.
    var namedPoints: [String] { ["anchor.afterWrite"] }

    /// Everything lives under the root.
    var survivingState: CrashSurvivingState { .underTheRoot }

    /// Creates the registry.
    func seed(_ root: URL) async throws {
        _ = try await AgentAccessRegistry.open(FabricPaths(root: root), profile: .host).generation()
    }

    /// The approval, then the widening.
    func operate(_ process: CrashProcess) async throws {
        let world = try await AnchoredWorld.open(process.incarnation.root)
        try await world.approve(on: [GrantWorld.alice], body: GrantWorld.body(.read, classes: [.read]))
        try await world.approve(on: [GrantWorld.alice], body: GrantWorld.body())
    }

    /// Reads, retries the widening, reads again.
    func recover(_ process: CrashProcess) async throws -> WideningObservation {
        let world = try await AnchoredWorld.open(process.incarnation.root)
        let before = await world.grants.current()
        try await world.approve(on: [GrantWorld.alice], body: GrantWorld.body())
        return WideningObservation(unanchoredBeforeRecovery: AnchoredWorld.isUnanchored(before), after: await AnchoredWorld.aliceGrant(world))
    }
}

/// Over alice's widened approval, records a step answer, denies a second client and removes it, with a file-backed
/// anchor under the root; the recovery reads, then retries the three writes as the app's next attempt would.
private struct AnswerDenialAndRemoval: CrashScenario {
    /// The step answered.
    static let step = try! StepID(bytes: Array(repeating: 3, count: 16))
    /// The terms of the row the answer is given for.
    static let terms = StepAnswerTerms(
        step: step, client: try! ClientKey(bytes: Array(repeating: 6, count: 16)), account: GrantWorld.alice, tool: try! CommandTag("send_message"),
        arguments: try! ArgumentDigest(bytes: Array(repeating: 5, count: 32)), expiresAt: ServerInstant(milliseconds: 1_800_000_000_000))

    /// None: no write here changes a grant set, so the anchor is never written.
    var namedPoints: [String] { [] }

    /// Everything lives under the root.
    var survivingState: CrashSurvivingState { .underTheRoot }

    /// Approves alice under Read and Send.
    func seed(_ root: URL) async throws {
        try await AnchoredWorld.open(root).approve(on: [GrantWorld.alice])
    }

    /// The answer, the denial and the removal.
    func operate(_ process: CrashProcess) async throws {
        let world = try await AnchoredWorld.open(process.incarnation.root)
        try await Self.decide(world)
    }

    /// Reads, retries the three writes, reads again.
    func recover(_ process: CrashProcess) async throws -> DecisionObservation {
        let world = try await AnchoredWorld.open(process.incarnation.root)
        let before = await world.grants.current()
        try await Self.decide(world)
        let removedKept = try await world.registry.snapshot().clients.contains { $0.identity.key == GrantWorld.script.key }
        return DecisionObservation(
            unanchoredBeforeRecovery: AnchoredWorld.isUnanchored(before), after: await AnchoredWorld.aliceGrant(world),
            answer: try await world.grants.answer(to: Self.terms), removedClientKept: removedKept)
    }

    /// Records the answer, denies the script client and removes it.
    private static func decide(_ world: GrantWorld) async throws {
        try await world.writer.record(.allowed, to: terms)
        try await world.writer.deny(try world.request(for: GrantWorld.script, verifiedFor: [GrantWorld.alice]))
        try await world.writer.remove(GrantWorld.script.key)
    }
}

/// The grant worlds of the crash scenarios: one root whose anchor is a file under it, so a kill leaves nothing outside
/// the root.
private enum AnchoredWorld {
    /// A world over `root` whose anchor is a file under it.
    static func open(_ root: URL) async throws -> GrantWorld {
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

    /// Whether `reading` refused every grant as unanchored.
    static func isUnanchored(_ reading: GrantSetReading) -> Bool {
        if case .anchorUnverified = reading {
            return true
        }
        return false
    }

    /// Claude Code's grant on alice, read afresh.
    static func aliceGrant(_ world: GrantWorld) async -> GrantState {
        await world.grants.noteChanged()
        switch await world.grants.current() {
        case .verified(let set):
            return set.grant(of: GrantWorld.claude.key, on: GrantWorld.alice)?.body == GrantWorld.body() ? .widened : .other("\(set)")
        case let reading:
            return .other("\(reading)")
        }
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
        try await AnchoredWorld.open(root).approve(on: [GrantWorld.alice])
    }

    /// The writes.
    func operate(_ process: CrashProcess) async throws {
        let world = try await AnchoredWorld.open(process.incarnation.root)
        try await world.writer.clearActivity(of: Self.file, before: 10, accounts: [GrantWorld.alice])
        try await world.writer.forgetAll(of: Self.file, accounts: [GrantWorld.alice])
    }

    /// Reads, retries the forget, reads again.
    func recover(_ process: CrashProcess) async throws -> ForgetObservation {
        let world = try await AnchoredWorld.open(process.incarnation.root)
        let before = await world.grants.current()
        try await world.writer.forgetAll(of: Self.file, accounts: [GrantWorld.alice])
        let snapshot = try await world.registry.snapshot()
        let forget = try await world.registry.controlRequests().first { request in
            if case .forgetAll = request.action { return true }
            return false
        }
        return ForgetObservation(
            unanchoredBeforeRecovery: AnchoredWorld.isUnanchored(before), clientsAfter: snapshot.clients.count,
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
        try await store.accessRequests().count + store.activity(after: 0, limit: 10).filter { $0.outcome != .appsForgotten }.count
    }

    /// The named point after write `index`.
    private static func reach(_ index: Int) throws {
        if CrashPoint("agentStore.afterWrite", index: index).reach() == .fail {
            throw AgentStoreWriteFailure.injected
        }
    }
}

/// Two quotas of one command, as the refund reads them.
private struct CommandQuotas: Sendable, Equatable, CustomStringConvertible {
    /// The day's sends.
    let sends: Int64
    /// The day's new conversations.
    let conversations: Int64

    /// Both, for a violation's text.
    var description: String { "\(sends) sends and \(conversations) new conversations" }
}

/// One refused client's two account-less count rows.
private struct RefusalCounts: Sendable, Equatable, CustomStringConvertible {
    /// Its refused `send_message` calls.
    let sends: Int64
    /// Its refused `read_messages` calls.
    let reads: Int64

    /// Both, for a violation's text.
    var description: String { "\(sends) refused sends and \(reads) refused reads" }
}

/// What the quota and count scenario reads at one instant.
private struct QuotaAndCountReading: Sendable, Equatable {
    /// The day's upload bytes.
    let upload: Int64
    /// The command's two quotas.
    let quotas: CommandQuotas
    /// The refused client's counts.
    let refusals: RefusalCounts
}

/// What the quota and count scenario's recovery saw.
private struct QuotaAndCountObservation: Sendable {
    /// Before the retry.
    let before: QuotaAndCountReading
    /// After the retry.
    let after: QuotaAndCountReading
}

/// The `agent.sqlite` writes `AgentStoreWrites` does not reach: over a command's two charged quotas and one refusal
/// already counted, a single upload charge (as `AgentStoreQuotas.charge(bytes:)` makes it), the refund of both quotas
/// (as `AgentStoreQuotas.refund` makes it) and one write of a refused client's counts of two tools (as
/// `ActivityRecorder.recordRefusals` makes it, one existing row and one new), each followed by its named point; the
/// recovery reads, then retries each write whose effect it does not read, as a retry that checks first would.
private struct QuotaAndCountWrites: CrashScenario {
    /// A homeserver instant.
    static let noon = ServerInstant(milliseconds: 20_000 * 86_400_000 + 43_200_000)
    /// The refused client.
    static let refused = GrantWorld.script.key
    /// The bytes the upload charges.
    static let uploadAfter: Int64 = 4_096
    /// The upload quota before the charge.
    static let uploadBefore: Int64 = 0
    /// The command's quotas the seed charges.
    static let quotasBefore = CommandQuotas(sends: 3, conversations: 2)
    /// The command's quotas after the refund of one of each.
    static let quotasAfter = CommandQuotas(sends: 2, conversations: 1)
    /// The refused client's counts the seed writes, its first refusal.
    static let refusalsBefore = RefusalCounts(sends: 1, reads: 0)
    /// Its counts after the batch of 3 sends and 2 reads.
    static let refusalsAfter = RefusalCounts(sends: 4, reads: 2)

    /// The point after each write.
    var namedPoints: [String] { ["agentStore.afterWrite"] }

    /// Everything lives under the root.
    var survivingState: CrashSurvivingState { .underTheRoot }

    /// Creates `agent.sqlite` with its file id, the command's charged quotas and the refused client's first count.
    func seed(_ root: URL) async throws {
        let store = try await AgentStatusStore.open(FabricPaths(root: root), profile: .host)
        _ = try await store.fileID()
        _ = try await store.chargeAccessQuotas([Self.charge(.sends, amount: 3, limit: 1_000), Self.charge(.newConversations, amount: 2, limit: 10)])
        try await store.countActivity([try Self.refusals(of: "send_message", count: 1)])
    }

    /// The writes.
    func operate(_ process: CrashProcess) async throws {
        let store = try await AgentStatusStore.open(FabricPaths(root: process.incarnation.root), profile: .host)
        try await Self.charge(store)
        try Self.reach(1)
        try await Self.refund(store)
        try Self.reach(2)
        try await Self.count(store)
        try Self.reach(3)
    }

    /// Reads, retries what did not land, reads again.
    func recover(_ process: CrashProcess) async throws -> QuotaAndCountObservation {
        let store = try await AgentStatusStore.open(FabricPaths(root: process.incarnation.root), profile: .host)
        let before = try await Self.reading(store)
        if before.upload != Self.uploadAfter {
            try await Self.charge(store)
        }
        if before.quotas != Self.quotasAfter {
            try await Self.refund(store)
        }
        if before.refusals != Self.refusalsAfter {
            try await Self.count(store)
        }
        return QuotaAndCountObservation(before: before, after: try await Self.reading(store))
    }

    /// The upload charge.
    private static func charge(_ store: AgentStatusStore) async throws {
        _ = try await store.chargeAccessQuota(charge(.uploadBytes, amount: uploadAfter, limit: 200 * 1_024 * 1_024))
    }

    /// The refund of one send and one new conversation.
    private static func refund(_ store: AgentStatusStore) async throws {
        try await store.refundAccessQuotas([charge(.sends, amount: 1, limit: 1_000), charge(.newConversations, amount: 1, limit: 10)])
    }

    /// The refused client's counts since its first refusal, in one write.
    private static func count(_ store: AgentStatusStore) async throws {
        try await store.countActivity([try refusals(of: "send_message", count: 3), try refusals(of: "read_messages", count: 2)])
    }

    /// What `store` holds now.
    private static func reading(_ store: AgentStatusStore) async throws -> QuotaAndCountReading {
        let rows = try await store.activity(after: 0, limit: 10).filter { $0.client == refused && $0.account == nil }
        return QuotaAndCountReading(
            upload: try await use(.uploadBytes, in: store),
            quotas: CommandQuotas(sends: try await use(.sends, in: store), conversations: try await use(.newConversations, in: store)),
            refusals: RefusalCounts(
                sends: rows.first { $0.tool == "send_message" }?.count ?? 0, reads: rows.first { $0.tool == "read_messages" }?.count ?? 0))
    }

    /// The day's use of `quota`.
    private static func use(_ quota: DailyQuota, in store: AgentStatusStore) async throws -> Int64 {
        try await store.accessQuotaUse(client: GrantWorld.claude.key, account: GrantWorld.alice, quota: quota, at: noon)
    }

    /// `amount` of `quota` within `limit`.
    private static func charge(_ quota: DailyQuota, amount: Int64, limit: Int64) -> QuotaCharge {
        QuotaCharge(client: GrantWorld.claude.key, account: GrantWorld.alice, quota: quota, amount: amount, limit: limit, at: noon)
    }

    /// `count` of the refused client's `client_not_approved` refusals of `tool`.
    private static func refusals(of tool: String, count: Int64) throws -> AccountlessCount {
        guard let item = AccountlessCount(client: refused, tool: tool, outcome: .refused(code: "client_not_approved"), count: count) else {
            throw AgentStoreWriteFailure.countBelowOne
        }
        return item
    }

    /// The named point after write `index`.
    private static func reach(_ index: Int) throws {
        if CrashPoint("agentStore.afterWrite", index: index).reach() == .fail {
            throw AgentStoreWriteFailure.injected
        }
    }
}

/// Why an agent-store scenario stopped.
private enum AgentStoreWriteFailure: Error {
    /// The named point failed, as the matrix injects.
    case injected
    /// A scenario built a count below 1, which no write takes.
    case countBelowOne
}
