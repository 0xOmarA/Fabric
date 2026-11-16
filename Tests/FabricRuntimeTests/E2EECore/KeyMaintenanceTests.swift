import FabricCore
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// The count authority and confirmation rules of `KeyMaintenance` (EI 1.13).
@Suite(.scratchDirectory)
struct KeyMaintenanceTests {
    /// Counts decoded from a sync response's `device_one_time_keys_count`.
    private static func counts(_ signed: Int64) throws -> Knowledge<OneTimeKeyCounts> {
        .known(try OneTimeKeyCounts(json: try JSONDocument.parse(Array("{\"signed_curve25519\":\(signed)}".utf8)).root))
    }

    /// A sync count from a request issued before the last upload response committed is ignored; one issued
    /// after it is recorded, and a count below 25 then asks for a batch while none is on its way.
    @Test func syncCountIssuedBeforeTheUploadResponseIsIgnored() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let keys = KeyMaintenance(creator: unit.creator)
        try await unit.write { txn throws(StoreFailure) in
            try OneTimeKeyReportStore.record(50, source: .uploadResponse, confirmation: .none, in: &txn)
        }
        let observed = try await unit.read { txn throws(StoreFailure) in try OneTimeKeyReportStore.report(in: txn) }
        guard case .found(let report) = observed else {
            Issue.record("no report")
            return
        }
        let stale = try CommitSeq(report.observed.value - 1)
        let low = try Self.counts(3)

        // Act
        let ignored = try await unit.write { txn throws(StoreFailure) in try keys.applyCounts(low, issuedAt: stale, in: &txn) }
        let accepted = try await unit.write { txn throws(StoreFailure) in try keys.applyCounts(low, issuedAt: report.observed, in: &txn) }

        // Assert
        #expect(ignored == .ignoredStale)
        #expect(accepted == .replenishing)
        #expect(try await unit.intents(of: UploadKeysKind.id) == 1)
        let after = try await unit.read { txn throws(StoreFailure) in try OneTimeKeyReportStore.report(in: txn) }
        guard case .found(let latest) = after else {
            Issue.record("no report")
            return
        }
        #expect(latest.signedCount == 3)
        #expect(latest.source == .syncResponse)
    }

    /// Responses without a count ask for one confirmation per streak: the first omission requests it, the
    /// next ones do not, and a consumed one-time key starts a new streak that asks once more.
    @Test func omittedCountsAskOnceUntilAKeyIsConsumed() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let keys = KeyMaintenance(creator: unit.creator)
        try await unit.write { txn throws(StoreFailure) in
            try OneTimeKeyReportStore.record(50, source: .uploadResponse, confirmation: .none, in: &txn)
        }
        let issued = try CommitSeq(100)
        let omitted = Knowledge<OneTimeKeyCounts>.unknown(.notReportedByServer)

        // Act
        let decisions = try await unit.write { txn throws(StoreFailure) in
            let first = try keys.applyCounts(omitted, issuedAt: issued, in: &txn)
            let second = try keys.applyCounts(omitted, issuedAt: issued, in: &txn)
            let third = try keys.applyCounts(omitted, issuedAt: issued, in: &txn)
            try keys.preKeyConsumed(in: &txn)
            let afterConsumption = try keys.applyCounts(omitted, issuedAt: issued, in: &txn)
            return [first, second, third, afterConsumption]
        }

        // Assert
        #expect(decisions == [.confirmationRequested, .confirmationAlreadyRequested, .confirmationAlreadyRequested, .confirmationRequested])
        #expect(try await unit.intents(of: UploadKeysKind.id) == 1)
    }

    /// A fallback report without `signed_curve25519` rotates only while a fallback key is published; an
    /// unknown report (an older server) never rotates, and a report that still lists the algorithm changes
    /// nothing.
    @Test func usedFallbackRotatesOnlyWhenPublishedAndReported() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let keys = KeyMaintenance(creator: unit.creator)
        let own = unit.own
        let issued = try CommitSeq(0)

        // Act
        let beforePublication = try await unit.write { txn throws(StoreFailure) in
            try keys.applyFallbackReport(.known([]), issuedAt: issued, in: &txn)
        }
        try await unit.write { txn throws(StoreFailure) in
            _ = try keys.createAccount(for: own, in: &txn)
            guard case .found(let account) = try OlmAccountStore.account(in: txn) else { return }
            let batch = IntentID.random()
            let plan = UploadPlan(oneTimeKeys: 1, fallback: .include, deviceKeys: .include)
            _ = try KeyBatchGeneration.generate(plan, account: account, device: own, batch: batch, in: &txn)
            try PreKeyStore.markPublished(batch: batch, now: ServerInstant(milliseconds: 1), in: &txn)
            try txn.execute(UnitIntentWipe.all, NoBindings(), effect: .bookkeeping)
        }
        let decisions = try await unit.write { txn throws(StoreFailure) in
            [
                try keys.applyFallbackReport(.unknown(.notReportedByServer), issuedAt: issued, in: &txn),
                try keys.applyFallbackReport(.known(["signed_curve25519"]), issuedAt: issued, in: &txn),
                try keys.applyFallbackReport(.known([]), issuedAt: issued, in: &txn),
            ]
        }

        // Assert
        #expect(beforePublication == .unchanged)
        #expect(decisions == [.unchanged, .unchanged, .rotating])
        #expect(try await unit.intents(of: UploadKeysKind.id) == 1)
    }

    /// An upload that carried no one-time keys and learns that the server holds fewer than 25 continues with a
    /// replenish, whatever its purpose: a fallback rotation planned while the stored count still said "enough" (a
    /// confirmation asked for meanwhile was a no-op beside it, found by W13.1's spec-minimum sweep) and a
    /// confirmation alike. An upload that carried keys ends there, so a server that keeps answering a low count cannot
    /// loop it, and a keyless upload that learns enough keys are left ends too.
    @Test func keylessUploadThatLearnsALowCountContinuesWithAReplenish() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let kind = UploadKeysKind(device: unit.own, sender: UnreachableServer(), custody: OpenCustody())
        let fallbackOnly: JSONValue = ["fallback_keys": ["signed_curve25519:AAAAAQ": "key"]]
        let withKeys: JSONValue = ["one_time_keys": ["signed_curve25519:AAAAAg": "key"], "fallback_keys": ["signed_curve25519:AAAAAQ": "key"]]
        let low = UploadKeysAnswer.stored(UploadKeysOutcome(signedCount: 0, serverDate: .known(ServerInstant(milliseconds: 1))))
        let enough = UploadKeysAnswer.stored(UploadKeysOutcome(signedCount: 30, serverDate: .known(ServerInstant(milliseconds: 1))))
        let rotation = Self.frozen(.replenish(.rotate), body: fallbackOnly)
        let confirmation = Self.frozen(.confirmCount, body: [:])
        let topUp = Self.frozen(.replenish(.asNeeded), body: withKeys)

        // Act
        let results = try await unit.write { txn throws(StoreFailure) in
            [
                try kind.record(.upload, low, rotation, in: &txn), try kind.record(.upload, low, confirmation, in: &txn),
                try kind.record(.upload, low, topUp, in: &txn), try kind.record(.upload, enough, rotation, in: &txn),
            ].map(Self.continuation)
        }

        // Assert
        #expect(results == [.replenish, .replenish, .done, .done])
    }

    /// A frozen upload of `purpose` with `body`.
    private static func frozen(_ purpose: UploadPurpose, body: JSONValue) -> UploadKeysPayload {
        UploadKeysPayload(purpose: purpose, stage: .frozen(FrozenUpload(batch: IntentID.random(), body: body, output: .noOutboundOutput)))
    }

    /// What a record step's result asks for next.
    private static func continuation(_ result: StepResult<UploadKeysStep, UploadKeysPayload>) -> UploadContinuation {
        switch result {
        case .next(.generate, let payload) where payload.purpose == .replenish(.asNeeded): .replenish
        case .succeeded: .done
        default: .other
        }
    }
}

/// What follows an upload's record step.
private enum UploadContinuation: Equatable {
    /// A replenish batch.
    case replenish
    /// Nothing: the intent succeeded.
    case done
    /// Anything else.
    case other}

/// Removes every intent: the upload the account creation queued is published by hand in these tests.
private enum UnitIntentWipe: StoreStatement {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM intent" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
