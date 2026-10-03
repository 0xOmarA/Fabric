package import FabricCore
package import FabricStore
internal import os

/// The Keychain capability every process holds, app and agent alike (EI 1.6): it maintains existing items and
/// can neither create nor replace a sealing key.
///
/// The watermark mirror rewrites only the watermark field of an item that already names this store and holds
/// the store's key, and only upwards; an item that is absent, belongs to another store, holds another key or
/// has an unknown layout is reported and left as it is. Deletion needs the user's `DestructiveConsent` for this account (backbone 5.4, E5).
///
/// ```swift
/// try await custodian.maintainer.recordWatermark(committed, for: account, store: identity.mirroredStore)
/// ```
package struct SealingKeyMaintainer: Sendable {
    /// The custodian whose threads and deadlines every call uses.
    let custodian: KeyCustodian

    /// Rewrites the item's watermark with `watermark`, a value the store has already committed; writes only
    /// when it is larger than the stored one. Called only by the owner's lease-scoped `CustodyMirror` (EI
    /// 1.7), which finishes its in-flight write before the writer closes, so two processes never write the
    /// mirror at once. The read and the update run as one job on the item's thread.
    ///
    /// EI 1.6 sketches `recordWatermark(_:for:)`; the store is named as well, by its ID and its key check, so that an
    /// item another process overwrote (K5) is refused with `itemLost(.mismatched)` instead of being given this store's
    /// watermark: one that embeds another store's ID (`otherStore`), and one that embeds this store's ID but holds
    /// another key (`keyCheckFailed`). It throws `MirrorWriteFailure` rather than EI 1.6's `CustodyFailure` (a BB 10.5
    /// change): a mirror write can never meet an existing item to refuse or a consent to check, so those cases are not
    /// representable, and a cancelled caller is told apart from a keychain that could not answer.
    package func recordWatermark(
        _ watermark: CustodyWatermark, for account: AccountKey, store: MirroredStore
    ) async throws(MirrorWriteFailure) -> MirrorWrite {
        let item = custodian.namespace.sealingKeyItem(account)
        let wait = await custodian.performMirrorWrite(on: item, account: account, deadline: .background) { backend in
            Self.rewrite(item, to: watermark, store: store, on: backend)
        }
        switch wait {
        case .answered(.success(let write)):
            return write
        case .answered(.failure(let failure)):
            Log.identity.notice("custody watermark mirror not written: \(String(describing: failure), privacy: .public)")
            throw failure
        case .deadlinePassed:
            throw .unavailable(.interactionRequired)
        case .cancelled:
            throw .cancelled
        }
    }

    /// Returns once no watermark write of `account` from this process can still reach the item: a write still
    /// queued behind another call is withdrawn and a running one is awaited, even when its caller's deadline
    /// already passed (a Keychain call is never cancelled, EI 1.6). The owner's `CustodyMirror.finish()` calls
    /// it before the writer closes, so the next owner never writes the item at the same time (EI 1.7, backbone
    /// 3.3).
    package func settleWatermarkWrites(for account: AccountKey) async {
        await custodian.settleMirrorWrites(on: custodian.namespace.sealingKeyItem(account))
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
        case .deadlinePassed:
            throw .unavailable(.interactionRequired)
        case .cancelled:
            throw .cancelled
        }
    }

    /// The blocking read-compare-update of the mirror, on the item's thread.
    private static func rewrite(
        _ item: KeychainItemName, to watermark: CustodyWatermark, store: MirroredStore, on backend: any KeychainBackend
    ) -> Result<MirrorWrite, MirrorWriteFailure> {
        let current: SealingItem
        switch backend.read(item) {
        case .failed(let status):
            switch status.outcome {
            case .itemNotFound: return .failure(.itemLost(.itemAbsent))
            case .unavailable(let reason): return .failure(.unavailable(reason))
            case .success, .duplicateItem: return .failure(.unavailable(.transient(code: status.code)))
            }
        case .found(let value):
            switch SealingItem.decode(value) {
            case .malformed(let defect): return .failure(.itemLost(.mismatched(.malformed(defect))))
            case .decoded(let decoded): current = decoded
            }
        }
        guard current.storeID == store.storeID else {
            return .failure(.itemLost(.mismatched(.otherStore)))
        }
        guard KeyCheck.of(current).matches(store.keyCheck) else {
            return .failure(.itemLost(.mismatched(.keyCheckFailed)))
        }
        guard current.watermark < watermark else {
            return .success(.alreadyAtLeast(current.watermark))
        }
        let status = backend.update(item, value: current.mirroring(watermark).encoded())
        switch status.outcome {
        case .success: return .success(.written(watermark))
        case .itemNotFound: return .failure(.itemLost(.itemAbsent))
        case .unavailable(let reason): return .failure(.unavailable(reason))
        case .duplicateItem: return .failure(.unavailable(.transient(code: status.code)))
        }
    }
}

/// The store a sealing-key item must belong to before its watermark is rewritten (EI 1.6: a mismatched item is
/// never overwritten). Both halves are needed: the embedded store ID catches a value copied from another store,
/// and the key check catches a value that names this store but holds another key.
package struct MirroredStore: Sendable, Equatable {
    /// The store ID the item must embed.
    package let storeID: StoreID
    /// The store's `key_check`, which the item's key must match.
    package let keyCheck: KeyCheck

    /// The store `storeID` whose key has the check `keyCheck`.
    package init(storeID: StoreID, keyCheck: KeyCheck) {
        self.storeID = storeID
        self.keyCheck = keyCheck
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
