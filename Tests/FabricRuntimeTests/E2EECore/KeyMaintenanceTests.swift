import FabricCore
import FabricE2EE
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
}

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
