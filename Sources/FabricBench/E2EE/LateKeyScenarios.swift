internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricStore
internal import FabricTestDoubles

/// `e2ee.redecrypt200OnLateKey`: the transaction that delivers a late key and decrypts the 200 events waiting for
/// it, the inline budget, commits within 20 ms (EI 1.33, 1.20).
///
/// `prepare` builds one input per run: a session whose 200 events are stored and recorded as waiting for their
/// key (`keyNotYetReceived`, with its key request), and the session's copy. Each run delivers the next copy in
/// one commit, so every run decrypts 200 events that have never been decrypted; a run that decrypts fewer fails.
package struct Redecrypt200OnLateKey: BenchScenario {
    /// `e2ee.redecrypt200OnLateKey`.
    package let name: ScenarioName
    /// Reported against a median of 20 ms.
    package let budget: Budget?
    /// Enough runs for a stable median; each consumes one prepared session.
    package let plan: MeasurementPlan
    /// Where the store goes.
    private let workspace = BenchWorkspace()
    /// The store and the runs' inputs, built by `prepare`.
    private let state = BenchSlot<LateKeyFixture>()

    /// The scenario with its budget.
    package init() throws(BenchCatalogError) {
        name = try ScenarioName.declared("e2ee.redecrypt200OnLateKey")
        budget = try Budget.declared(.median, limit: .milliseconds(20))
        /* Fixed positive counts are always valid; the standard plan is only the type's required fallback. */
        plan = (try? MeasurementPlan(warmups: 3, measuredRuns: 20)) ?? .standard
    }

    /// Stores one session's waiting events per run.
    package func prepare() async throws(BenchFailure) {
        try workspace.create()
        let store = try await PreparedStore.create(in: workspace)
        let runs = plan.warmups + plan.measuredRuns
        let inline = DecryptionBudget.standard.inlineEvents
        let fixture: LateKeyFixture
        do throws(StoreFailure) {
            let backup = try BenchInvariant.lifted("backup version") { () throws(JSONDecodingError) in try BackupVersion("1") }
            let room = try BenchInvariant.lifted("room id") { () throws(IdentifierError) in try RoomId("!latekey:bench.example") }
            let ingest = store.ingest()
            var inputs: [LateKeyRun] = []
            for run in 0..<runs {
                let session = try BenchSession.encrypt(count: inline, label: "late\(run)", in: room)
                let waiting = try await LateKeyWaiting.record([session], in: room, store: store, ingest: ingest)
                inputs.append(LateKeyRun(copies: [try session.copy(in: room, provenance: .backup(backup))], waiting: waiting))
            }
            fixture = LateKeyFixture(store: store, decryption: ingest.decryption, runs: BenchQueue(inputs))
        } catch {
            throw .preparation(.seeding(.store(error)))
        }
        state.set(fixture)
    }

    /// Delivers the next session and checks that its 200 waiting events decrypted.
    package func iterate() async throws(BenchFailure) {
        let summary = try await LateKeyDelivery.next(from: state.get())
        guard summary.decrypted == DecryptionBudget.standard.inlineEvents else {
            throw .iteration(.unexpectedCount(expected: DecryptionBudget.standard.inlineEvents, actual: summary.decrypted))
        }
    }

    /// Releases the writer and removes the store.
    package func teardown() async {
        await state.get()?.store.release()
        workspace.remove()
    }
}

/// `e2ee.fourHundredForwardedKeysDecryptAtMostTwoHundredInline`: one transaction imports 400 forwarded keys, each
/// with one waiting event; exactly 200 events decrypt inline, notify candidates first, and the other 200
/// sessions are marked for the re-decryption job (backbone 2.3, EI 1.20, attack R2-PERFORMANCE-11).
///
/// What this scenario bounds is the count: however many keys a transaction imports, it decrypts at most 200
/// waiting events, so its time cannot grow with the keys' backlog. The count gates in the unit suite
/// (`DecryptionCountTests`); every run here checks it again, exactly 200 decrypted and 200 sessions deferred, so a
/// run that skipped the work fails instead of being reported fast, and its time is reported only. EI 1.33's 20 ms row bounds the
/// inline re-decryption, which `redecrypt200OnLateKey` measures alone. This transaction also merges 400 session
/// copies (insert, key-request fulfilment, waiting lookup): EI 1.33 budgets that work only per to-device batch
/// of 100 keys (40 ms, Olm decryption included), so no row is this transaction's limit. On the development Mac
/// the transaction takes about 36 ms, of which merging the 400 copies with nothing waiting takes about 19 ms.
///
/// The forwarded copies enter the decryption service after their Olm decryption and acceptance, which the
/// to-device batch measures (`toDevice100RoomKeys`); the full path, from Olm-encrypted forwards to the drained
/// job, is `ForwardedKeyInteropTests.fourHundredForwardedKeysDecryptAtMostTwoHundredInline` against vodozemac.
/// `prepare` builds one input per run: 400 sessions whose events are stored and waiting, every fourth event a
/// notify candidate, and their forwarded copies from another device of the account.
package struct FourHundredForwardedKeysDecryptAtMostTwoHundredInline: BenchScenario {
    /// `e2ee.fourHundredForwardedKeysDecryptAtMostTwoHundredInline`.
    package let name: ScenarioName
    /// No time target: the row is the inline count, which every run checks.
    package let budget: Budget?
    /// Enough runs for a stable median; each consumes 400 prepared sessions.
    package let plan: MeasurementPlan
    /// Where the store goes.
    private let workspace = BenchWorkspace()
    /// The store and the runs' inputs, built by `prepare`.
    private let state = BenchSlot<LateKeyFixture>()

    /// Forwarded keys per transaction.
    static let keys = 400
    /// Every how many events one is a notify candidate.
    static let candidateStride = 4

    /// The scenario.
    package init() throws(BenchCatalogError) {
        name = try ScenarioName.declared("e2ee.fourHundredForwardedKeysDecryptAtMostTwoHundredInline")
        budget = nil
        /* Fixed positive counts are always valid; the standard plan is only the type's required fallback. */
        plan = (try? MeasurementPlan(warmups: 3, measuredRuns: 15)) ?? .standard
    }

    /// Stores 400 sessions' waiting events per run.
    package func prepare() async throws(BenchFailure) {
        try workspace.create()
        let store = try await PreparedStore.create(in: workspace)
        let runs = plan.warmups + plan.measuredRuns
        let fixture: LateKeyFixture
        do throws(StoreFailure) {
            let room = try BenchInvariant.lifted("room id") { () throws(IdentifierError) in try RoomId("!forwarded:bench.example") }
            let forwarder = try BenchSender.generate(store.device.user, device: "OTHERDEVICE")
            let ingest = store.ingest()
            var inputs: [LateKeyRun] = []
            for run in 0..<runs {
                let sessions = try (0..<Self.keys).map { index throws(StoreFailure) in
                    try BenchSession.encrypt(count: 1, label: "f\(run)s\(index)", in: room)
                }
                let waiting = try await LateKeyWaiting.record(sessions, in: room, store: store, ingest: ingest, candidateStride: Self.candidateStride)
                let copies = try sessions.map { session throws(StoreFailure) in
                    try session.copy(in: room, provenance: .forwarded(by: forwarder.evidence))
                }
                inputs.append(LateKeyRun(copies: copies, waiting: waiting))
            }
            fixture = LateKeyFixture(store: store, decryption: ingest.decryption, runs: BenchQueue(inputs))
        } catch {
            throw .preparation(.seeding(.store(error)))
        }
        state.set(fixture)
    }

    /// Delivers the next 400 forwarded keys and checks the inline budget and the deferred sessions.
    package func iterate() async throws(BenchFailure) {
        let summary = try await LateKeyDelivery.next(from: state.get())
        let inline = DecryptionBudget.standard.inlineEvents
        guard summary.attempted == inline, summary.decrypted == inline else {
            throw .iteration(.unexpectedCount(expected: inline, actual: summary.decrypted))
        }
        guard summary.deferredSessions == Self.keys - inline else {
            throw .iteration(.unexpectedCount(expected: Self.keys - inline, actual: summary.deferredSessions))
        }
    }

    /// Releases the writer and removes the store.
    package func teardown() async {
        await state.get()?.store.release()
        workspace.remove()
    }
}

/// What a late-key scenario prepares.
private struct LateKeyFixture: Sendable {
    /// The store.
    let store: DecryptionBenchStore
    /// The service that recorded the waiting events and delivers the keys.
    let decryption: DecryptionService
    /// One input per run.
    let runs: BenchQueue<LateKeyRun>
}

/// One run's input: the copies one transaction delivers and how many events wait for them.
private struct LateKeyRun: Sendable {
    /// The session copies.
    let copies: [BenchCopy]
    /// The events waiting for them.
    let waiting: Int
}

/// Recording events as waiting for their keys.
private enum LateKeyWaiting {
    /// Stores the events of `sessions` and runs DC's batch step on them without their keys, in one commit each,
    /// so every event is recorded `keyNotYetReceived`; when `candidateStride` is given, every such event (the
    /// last of each stride) is a notify candidate. Returns how many events wait, and fails unless all of them do.
    static func record(
        _ sessions: [BenchSession], in room: RoomId, store: DecryptionBenchStore, ingest: CryptoIngest, candidateStride: Int? = nil
    ) async throws(StoreFailure) -> Int {
        let refs = try await store.store(sessions, in: room)
        if let stride = candidateStride {
            store.relevance.mark(refs.enumerated().filter { $0.offset % stride == stride - 1 }.map(\.element.nid))
        }
        let summary = try await store.decrypt(refs, in: room, prepared: .none, with: ingest)
        let waiting = summary.undecryptable[.keyNotYetReceived] ?? 0
        guard waiting == refs.count else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "\(refs.count - waiting) events do not wait for their key"))
        }
        return waiting
    }
}

/// Delivering one run's keys.
private enum LateKeyDelivery {
    /// Delivers the next input of `fixture` in one commit and returns what the late keys decrypted.
    static func next(from fixture: LateKeyFixture?) async throws(BenchFailure) -> LateKeySummary {
        guard let fixture else {
            throw .iteration(.unexpectedCount(expected: 1, actual: 0))
        }
        guard let run = fixture.runs.next() else {
            throw .iteration(.noMeasuredRuns)
        }
        let summary: DeliverySummary
        do throws(StoreFailure) {
            summary = try await fixture.store.deliver(run.copies, through: fixture.decryption)
        } catch {
            throw .iteration(.seeding(.store(error)))
        }
        guard summary.stored == run.copies.count else {
            throw .iteration(.unexpectedCount(expected: run.copies.count, actual: summary.stored))
        }
        return summary.lateKeys
    }
}
