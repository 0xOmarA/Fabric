internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
package import FabricStore
internal import os

/// Decides and generates one `/keys/upload` batch inside the freezing transaction (EI 1.13).
///
/// The decision reads the last authoritative count: below 25, the batch tops the server up to 50 one-time keys
/// (V7). A fallback key joins when none is published or on its way, or when the server reported the published
/// one used. The device keys join while they are not published. Key IDs come from the account's never-reused
/// counter, the private halves are sealed into `prekey` in the same transaction that freezes the body, and the
/// custody watermark advances with them, so the body can only ever be re-sent as it is.
///
/// ```swift
/// switch try KeyBatchGeneration.plan(for: purpose, account: stored, in: txn) {
/// case .upload(let plan): let batch = try KeyBatchGeneration.generate(plan, ...)
/// case .confirmation: ...   // the empty body
/// case .nothing: ...        // the server holds enough keys
/// }
/// ```
package enum KeyBatchGeneration {
    /// The count below which a batch is generated.
    package static let lowWatermark: Int64 = 25
    /// The count a batch tops the server up to (vodozemac's limit, V7).
    package static let target: Int64 = 50

    /// What the next upload for `purpose` should carry.
    package static func plan(
        for purpose: UploadPurpose, account: StoredOlmAccount, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> UploadDecision {
        guard case .replenish(let rotation) = purpose else {
            return .confirmation
        }
        let deviceKeys: Inclusion =
            switch account.deviceKeysState {
            case .unpublished, .uploading: .include
            case .published: .omit
            }
        let count: Int64
        switch try OneTimeKeyReportStore.report(in: txn) {
        case .found(let report):
            count = report.signedCount
        case .confirmedAbsent:
            guard case .include = deviceKeys else {
                return .confirmation
            }
            count = 0
        }
        let oneTimeKeys = count < lowWatermark ? target - max(count, 0) : 0
        let pendingFallbacks =
            try PreKeyStore.keys(.fallback, state: .published, in: txn).count
            + PreKeyStore.keys(.fallback, state: .uploading, in: txn).count
            + PreKeyStore.keys(.fallback, state: .generated, in: txn).count
        let fallback: Inclusion =
            switch (rotation, pendingFallbacks) {
            case (.rotate, _), (.asNeeded, 0): .include
            case (.asNeeded, _): .omit
            }
        guard oneTimeKeys > 0 || fallback == .include || deviceKeys == .include else {
            return .nothing
        }
        return .upload(UploadPlan(oneTimeKeys: oneTimeKeys, fallback: fallback, deviceKeys: deviceKeys))
    }

    /// Generates the keys of `plan` as batch `batch`, stores them as uploading, and returns the frozen upload.
    package static func generate(
        _ plan: UploadPlan, account: StoredOlmAccount, device: OwnDevice, batch: IntentID, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> BatchGeneration {
        let kinds = Array(repeating: PreKeyKind.oneTime, count: Int(plan.oneTimeKeys)) + (plan.fallback == .include ? [.fallback] : [])
        var body = JSONObject()
        if case .include = plan.deviceKeys {
            guard let deviceKeys = try? JSONDocument.parse(account.deviceKeys).root.value() else {
                return .failed(.storedDeviceKeysUnreadable)
            }
            body["device_keys"] = deviceKeys
            try OlmAccountStore.setDeviceKeysState(.uploading, in: &txn)
        }
        guard !kinds.isEmpty else {
            return .generated(FrozenUpload(batch: batch, body: .object(body), output: .noOutboundOutput))
        }
        let count: KeyIdCount
        do {
            count = try KeyIdCount(Int64(kinds.count))
        } catch {
            return .failed(.batchTooLarge)
        }
        let reservation = try OlmAccountStore.reserveKeyIds(count, in: &txn)
        var keys: [NewPreKey] = []
        var oneTime = JSONObject()
        var fallback = JSONObject()
        for (id, kind) in zip(reservation.ids, kinds) {
            let privateKey: Curve25519PrivateKey
            let signed: JSONValue
            do {
                privateKey = try Curve25519PrivateKey.generate()
                signed = try KeySigning.preKey(privateKey.publicKey, kind: kind, by: device, with: account.secrets.signingKey)
            } catch {
                return .failed(.keyGenerationFailed)
            }
            keys.append(NewPreKey(id: id, kind: kind, privateKey: privateKey, signedJSON: signed.encoded()))
            let name = JSONKey("signed_curve25519:\(id.text)")
            switch kind {
            case .oneTime: oneTime[name] = signed
            case .fallback: fallback[name] = signed
            }
        }
        let watermark = try PreKeyStore.insert(keys, batch: batch, in: &txn)
        try PreKeyStore.markUploading(batch: batch, in: &txn)
        try PreKeyRetention.pruneOneTimeKeys(in: &txn)
        if !oneTime.members.isEmpty {
            body["one_time_keys"] = .object(oneTime)
        }
        if !fallback.members.isEmpty {
            body["fallback_keys"] = .object(fallback)
        }
        Log.crypto.info(
            "key batch generated: \(plan.oneTimeKeys, privacy: .public) one-time keys, fallback \(plan.fallback == .include, privacy: .public)"
        )
        return .generated(FrozenUpload(batch: batch, body: .object(body), output: .committed(watermark)))
    }
}

/// What the next upload should carry.
package enum UploadDecision: Sendable, Equatable {
    /// A batch of keys (and possibly the device keys).
    case upload(UploadPlan)
    /// The empty body that asks the server for its count.
    case confirmation
    /// Nothing: the server holds enough keys, a fallback is published and the device keys are published.
    case nothing
}

/// The contents of one batch.
package struct UploadPlan: Sendable, Equatable {
    /// How many one-time keys to generate.
    package let oneTimeKeys: Int64
    /// Whether a new fallback key joins.
    package let fallback: Inclusion
    /// Whether the device keys join.
    package let deviceKeys: Inclusion

    /// A plan from its parts.
    package init(oneTimeKeys: Int64, fallback: Inclusion, deviceKeys: Inclusion) {
        self.oneTimeKeys = oneTimeKeys
        self.fallback = fallback
        self.deviceKeys = deviceKeys
    }
}

/// Whether a part joins a body.
package enum Inclusion: Sendable, Equatable {
    /// It joins.
    case include
    /// It does not.
    case omit
}

/// What `generate` produced.
package enum BatchGeneration: Sendable {
    /// The frozen upload.
    case generated(FrozenUpload)
    /// Nothing could be generated; a Fabric or primitive fault, logged by the caller.
    case failed(BatchGenerationFault)
}

/// Why a batch could not be generated.
package enum BatchGenerationFault: Sendable, Equatable {
    /// The stored `device_keys` bytes do not parse.
    case storedDeviceKeysUnreadable
    /// More keys than one reservation allows.
    case batchTooLarge
    /// A key could not be generated or signed.
    case keyGenerationFailed
}
