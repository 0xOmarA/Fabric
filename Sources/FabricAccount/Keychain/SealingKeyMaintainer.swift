package import FabricCore
package import FabricStore
internal import os

/// The Keychain capability every process holds, app and agent alike (EI 1.6): it maintains existing items and
/// can neither create nor replace a sealing key.
///
/// The watermark mirror rewrites only the watermark field of an item that already names this store, and only
/// upwards; an item that is absent, belongs to another store or has an unknown layout is reported and left as
/// it is. Deletion needs the user's `DestructiveConsent` for this account (backbone 5.4, E5).
///
/// ```swift
/// try await custodian.maintainer.recordWatermark(committed, for: account, store: storeID)
/// ```
package struct SealingKeyMaintainer: Sendable {
    /// The custodian whose threads and deadlines every call uses.
    let custodian: KeyCustodian

    /// Rewrites the item's watermark with `watermark`, a value the store has already committed; writes only
    /// when it is larger than the stored one. Called only by the owner's lease-scoped `CustodyMirror` (EI
    /// 1.7), which finishes its in-flight write before the writer closes, so two processes never write the
    /// mirror at once. The read and the update run as one job on the item's thread.
    ///
    /// EI 1.6 sketches `recordWatermark(_:for:)`; the store is named as well so that a value another store's
    /// item holds (K5) is refused instead of being given this store's watermark.
    package func recordWatermark(
        _ watermark: CustodyWatermark, for account: AccountKey, store: StoreID
    ) async throws(CustodyFailure) -> MirrorWrite {
        let item = custodian.namespace.sealingKeyItem(account)
        let wait = await custodian.perform(on: item, account: account, deadline: .background) { backend in
            Self.rewrite(item, to: watermark, store: store, on: backend)
        }
        switch wait {
        case .answered(.success(let write)):
            return write
        case .answered(.failure(let failure)):
            Log.identity.notice("custody watermark mirror not written: \(String(describing: failure), privacy: .public)")
            throw failure
        case .deadlinePassed, .cancelled:
            throw .unavailable(.interactionRequired)
        }
    }

    /// Deletes the sealing-key item of `account`; only the logout journal (consent recorded at
    /// `stoppingOwners`) and the consent-gated cleanup call it. An item already gone counts as deleted, so a
    /// killed journal step repeats safely; `unavailable` (including `-25244` in the agent) leaves the step for
    /// the app (EI 1.11).
    package func deleteSealingKey(_ account: AccountKey, consent: DestructiveConsent) async throws(CustodyFailure) {
        guard consent.subject == .account(account) else {
            throw .consentForAnotherSubject
        }
        let item = custodian.namespace.sealingKeyItem(account)
        let wait = await custodian.perform(on: item, account: account, deadline: .background) { backend in
            backend.delete(item)
        }
        switch wait {
        case .answered(let status):
            switch status.outcome {
            case .success, .itemNotFound: return
            case .unavailable(let reason): throw .unavailable(reason)
            case .duplicateItem: throw .unavailable(.transient(code: status.code))
            }
        case .deadlinePassed, .cancelled:
            throw .unavailable(.interactionRequired)
        }
    }

    /// The blocking read-compare-update of the mirror, on the item's thread.
    private static func rewrite(
        _ item: KeychainItemName, to watermark: CustodyWatermark, store: StoreID, on backend: any KeychainBackend
    ) -> Result<MirrorWrite, CustodyFailure> {
        let current: SealingItem
        switch backend.read(item) {
        case .failed(let status):
            switch status.outcome {
            case .itemNotFound: return .failure(.itemAbsent)
            case .unavailable(let reason): return .failure(.unavailable(reason))
            case .success, .duplicateItem: return .failure(.unavailable(.transient(code: status.code)))
            }
        case .found(let value):
            switch SealingItem.decode(value) {
            case .malformed(let defect): return .failure(.itemMismatched(.malformed(defect)))
            case .decoded(let decoded): current = decoded
            }
        }
        guard current.storeID == store else {
            return .failure(.itemMismatched(.otherStore))
        }
        guard current.watermark < watermark else {
            return .success(.alreadyAtLeast(current.watermark))
        }
        let status = backend.update(item, value: current.mirroring(watermark).encoded())
        switch status.outcome {
        case .success: return .success(.written(watermark))
        case .itemNotFound: return .failure(.itemAbsent)
        case .unavailable(let reason): return .failure(.unavailable(reason))
        case .duplicateItem: return .failure(.unavailable(.transient(code: status.code)))
        }
    }
}

/// What a watermark mirror write did.
package enum MirrorWrite: Sendable, Equatable {
    /// The item now records this watermark.
    case written(CustodyWatermark)
    /// The item already recorded this watermark or a larger one; nothing was written.
    case alreadyAtLeast(CustodyWatermark)

    /// The watermark the item records afterwards.
    package var recorded: CustodyWatermark {
        switch self {
        case .written(let watermark), .alreadyAtLeast(let watermark): watermark
        }
    }
}
