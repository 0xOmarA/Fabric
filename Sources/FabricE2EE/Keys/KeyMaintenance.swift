package import FabricCore
package import FabricJSON
package import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// The one-time and fallback key lifecycle of this device (EI 1.12, 1.13): it reads what sync and uploads
/// report about the server's keys and makes sure the one `e2ee.uploadKeys` intent exists when keys are needed.
///
/// Count authority: a count is recorded only from an upload response or from a sync response whose request
/// was issued after the last upload response committed, so an upload in flight never triggers a second
/// batch. A sync response without `device_one_time_keys_count` is unknown, not zero (S1, backbone 5.5): it
/// asks for one confirmation, an empty upload whose response carries the count, and no more until the streak
/// ends (a sync reports counts, a pre-key message consumes a key, or an upload completes).
///
/// Everything here runs inside the caller's fenced transaction and only creates intents (C40).
///
/// ```swift
/// let keys = KeyMaintenance(creator: IntentCreator(kinds: registry))
/// try keys.applyCounts(metadata.oneTimeKeyCounts, issuedAt: segment.issuedAtCommit, in: &txn)
/// try keys.applyFallbackReport(metadata.unusedFallbackKeyTypes, issuedAt: segment.issuedAtCommit, in: &txn)
/// ```
package struct KeyMaintenance: Sendable {
    /// The algorithm whose count drives generation.
    package static let signedAlgorithm: JSONKey = "signed_curve25519"

    /// Creates the upload intent.
    private let creator: IntentCreator

    /// Key maintenance creating its intents through `creator`, whose registry holds `UploadKeysKind`.
    package init(creator: IntentCreator) {
        self.creator = creator
    }

    /// Creates this device's Olm account (identity keys and signed device keys) when the store has none, and
    /// asks for the first upload, which carries the device keys with the first one-time and fallback keys
    /// (the bootstrap item `deviceKeysPublished`, EI 1.12).
    package func createAccount(for device: OwnDevice, in txn: inout WriteTransaction) throws(StoreFailure) -> AccountCreation {
        if case .found = try OlmAccountStore.account(in: txn) {
            return .alreadyPresent
        }
        let account: NewOlmAccount
        do {
            account = try DeviceIdentity.generate(for: device)
        } catch {
            Log.crypto.fault("device identity generation failed: \(String(describing: error), privacy: .public)")
            return .failed(error)
        }
        try OlmAccountStore.create(account, in: &txn)
        _ = try requestUpload(.replenish(.asNeeded), in: &txn)
        return .created
    }

    /// Applies the one-time key counts of a sync response whose request was issued at `issuedAt`.
    @discardableResult
    package func applyCounts(
        _ counts: Knowledge<OneTimeKeyCounts>, issuedAt: CommitSeq, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> CountDecision {
        let report = try OneTimeKeyReportStore.report(in: txn)
        switch counts {
        case .known(let known):
            if case .found(let previous) = report, case .stale = Self.freshness(issuedAt: issuedAt, after: previous) {
                return .ignoredStale
            }
            let count = known.counts[Self.signedAlgorithm.rawValue] ?? 0
            try OneTimeKeyReportStore.record(count, source: .syncResponse, confirmation: .none, in: &txn)
            guard count < KeyBatchGeneration.lowWatermark, case .idle = try batchActivity(in: txn) else {
                return .recorded
            }
            _ = try requestUpload(.replenish(.asNeeded), in: &txn)
            return .replenishing
        case .confirmedAbsent, .unknown, .unavailable:
            return try confirmOmittedCount(report, in: &txn)
        }
    }

    /// Applies `device_unused_fallback_key_types` of a sync response whose request was issued at `issuedAt`:
    /// a known list without `signed_curve25519` while a fallback key is published means the server handed it
    /// out, so a new one is published; an unknown list (older servers) never rotates (EI 1.13).
    @discardableResult
    package func applyFallbackReport(
        _ types: Knowledge<[String]>, issuedAt: CommitSeq, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> FallbackDecision {
        guard case .known(let unused) = types, !unused.contains(Self.signedAlgorithm.rawValue) else {
            return .unchanged
        }
        if case .found(let report) = try OneTimeKeyReportStore.report(in: txn),
            case .stale = Self.freshness(issuedAt: issuedAt, after: report)
        {
            return .unchanged
        }
        guard !(try PreKeyStore.keys(.fallback, state: .published, in: txn)).isEmpty, case .idle = try batchActivity(in: txn)
        else {
            return .unchanged
        }
        _ = try requestUpload(.replenish(.rotate), in: &txn)
        return .rotating
    }

    /// A pre-key message consumed one of this device's one-time keys: the server's count moved, so the current
    /// streak of omitted counts may ask for a confirmation again (EI 1.13).
    package func preKeyConsumed(in txn: inout WriteTransaction) throws(StoreFailure) {
        try OneTimeKeyReportStore.setConfirmation(.none, in: &txn)
    }

    /// Makes sure the one upload intent exists for `purpose`; a live upload makes this a no-op.
    @discardableResult
    package func requestUpload(_ purpose: UploadPurpose, in txn: inout WriteTransaction) throws(StoreFailure) -> IntentInsertion {
        try creator.insert(
            NewIntent<UploadKeysKind>(
                id: IntentID.random(), payload: UploadKeysPayload(purpose: purpose, stage: .planned), key: UploadKeysPayload.key,
                source: .internalWork, dependencies: [], trace: TraceID.random()),
            in: &txn)
    }

    /// The one confirmation of a streak of responses without a count.
    private func confirmOmittedCount(_ report: OneTimeKeyReportRead, in txn: inout WriteTransaction) throws(StoreFailure)
        -> CountDecision
    {
        switch report {
        case .found(let report):
            guard case .none = report.confirmation else {
                return .confirmationAlreadyRequested
            }
            try OneTimeKeyReportStore.setConfirmation(.requested, in: &txn)
        case .confirmedAbsent:
            guard case .found(let account) = try OlmAccountStore.account(in: txn), case .published = account.deviceKeysState else {
                return .awaitingFirstUpload
            }
        }
        _ = try requestUpload(.confirmCount, in: &txn)
        Log.crypto.info("one-time key count omitted by the server; one confirmation requested")
        return .confirmationRequested
    }

    /// Whether a batch is generated or uploading.
    private func batchActivity(in txn: borrowing WriteTransaction) throws(StoreFailure) -> BatchActivity {
        for kind in PreKeyKind.allCases {
            for state in [PreKeyState.generated, .uploading] where !(try PreKeyStore.keys(kind, state: state, in: txn)).isEmpty {
                return .inFlight
            }
        }
        return .idle
    }

    /// Whether a sync response issued at `issuedAt` may overrule `report`: not when the report came from an
    /// upload response that committed after the request was issued.
    private static func freshness(issuedAt: CommitSeq, after report: OneTimeKeyReport) -> ReportFreshness {
        switch report.source {
        case .uploadResponse where issuedAt < report.observed: .stale
        case .uploadResponse, .syncResponse: .current
        }
    }
}

/// What `createAccount` did.
package enum AccountCreation: Sendable, Equatable {
    /// A new account was stored and its first upload requested.
    case created
    /// The store already holds the account.
    case alreadyPresent
    /// The keys could not be generated or signed.
    case failed(KeySigningError)
}

/// What a sync response's counts did.
package enum CountDecision: Sendable, Equatable {
    /// The count was recorded and is high enough.
    case recorded
    /// The count was recorded and a batch was requested.
    case replenishing
    /// The request was issued before the last upload response committed; its count was ignored.
    case ignoredStale
    /// The count was omitted and the one confirmation of this streak was requested.
    case confirmationRequested
    /// The count was omitted and this streak already asked for its confirmation.
    case confirmationAlreadyRequested
    /// The count was omitted before the device's first upload; the bootstrap upload will report it.
    case awaitingFirstUpload
}

/// What a sync response's fallback report did.
package enum FallbackDecision: Sendable, Equatable {
    /// Nothing to do.
    case unchanged
    /// A new fallback key was requested.
    case rotating
}

/// Whether keys are on their way to the server.
private enum BatchActivity {
    /// A batch is generated or uploading.
    case inFlight
    /// No batch exists.
    case idle
}

/// Whether a sync response may overrule the stored report.
private enum ReportFreshness {
    /// Issued after the report was recorded.
    case current
    /// Issued before an upload response that is already recorded.
    case stale
}
