internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
internal import os

/// Applies one `/keys/query` response to the users a query covered (EI 1.14), inside the recording
/// transaction.
///
/// Per user: a server named in `failures` makes the user `failing` (unless a newer dirty mark wants another
/// query). A user whose stored list came from a later query (`applied_gen` above the generation this query was
/// issued at) is left exactly as it is: that newer answer already holds the list, and writing the older one would
/// mark a newer device deleted or bring back a removed one (spec "Tracking the device list for a user": the client
/// MUST guard against an earlier request completing last). Otherwise every listed device is validated and stored (a
/// malformed or badly signed device is refused alone, logged and kept with why as the user's wrongly listed devices,
/// `WrongListingStore`, which the answer replaces), devices the server no longer lists are marked
/// deleted, the cross-signing keys are checked and stored, the user's master key is compared with its pin
/// (`IdentityPins.observe`, EI 1.23: the previous key survives only in the pin), and the user becomes `fresh` at this
/// commit only if its dirty generation did not move since the query was issued. An answer merely overtaken by a dirty
/// mark, with no later answer applied, is written all the same: it is the newest list there is, the list stays dirty
/// for the next query, and a newly tracked user's devices are known one round trip sooner. Sessions and decrypted
/// events of the written users that recorded a pending sender evidence are upgraded to the device the list now names
/// (`PendingEvidence`, EI 1.16 step 4).
///
/// ```swift
/// let summary = try DeviceQueryApplication.apply(result, to: batch, validation: .at(serverDate), in: &txn)
/// ```
package enum DeviceQueryApplication {
    /// Applies `result` to `batch`; users of the batch the response does not mention are treated as having no
    /// devices (the server answered for them).
    package static func apply(
        _ result: DeviceKeysQueryResult, to batch: [PendingQuery], validation: ListValidation, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> DeviceQuerySummary {
        var summary = DeviceQuerySummary()
        var answered: [UserNid: UserId] = [:]
        for query in batch {
            guard !result.failedServers.contains(query.user.server.rawValue) else {
                try TrackedUserStore.recordFailure(query, in: &txn)
                summary.failed += 1
                continue
            }
            guard try !isSuperseded(query, in: txn) else {
                summary.stillDirty += 1
                continue
            }
            answered[query.nid] = query.user
            let listed = result.devices[query.user] ?? [:]
            var wrong: [WrongListing] = []
            for (id, decoded) in listed.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                let outcome = try store(decoded, id: id, owner: query, in: &txn)
                summary.add(outcome)
                if case .refused(let refusal) = outcome {
                    wrong.append(WrongListing(device: id.rawValue, refusal: refusal))
                }
            }
            // A device Fabric knows and the server now lists wrongly keeps its known keys, as a known device listed with
            // other keys does (C64): it is no wrongly listed device, which only an ID Fabric never stored is.
            let known = Set(try DeviceStore.devices(of: query.nid, in: txn).filter { $0.listing == .listed }.map(\.id.rawValue))
            try WrongListingStore.replace(wrong.filter { !known.contains($0.device) }, of: query.user, nid: query.nid, in: &txn)
            _ = try DeviceStore.markUnlisted(query.user, user: query.nid, keeping: Set(listed.keys), in: &txn)
            try CrossSigningKeys.store(
                ListedCrossSigningKeys(
                    master: result.masterKeys[query.user]?.validValue, selfSigning: result.selfSigningKeys[query.user]?.validValue,
                    userSigning: result.userSigningKeys[query.user]?.validValue),
                of: query.user, nid: query.nid, in: &txn)
            try IdentityPins.observe(query.user, nid: query.nid, in: &txn)
            switch try TrackedUserStore.recordQueried(query, validation: validation, in: &txn) {
            case .fresh: summary.fresh += 1
            case .stillDirty: summary.stillDirty += 1
            }
        }
        summary.upgradedEvidence = try PendingEvidence.listsArrived(for: answered, in: &txn)
        Log.crypto.info(
            "device query applied: \(summary.fresh, privacy: .public) fresh, \(summary.stillDirty, privacy: .public) still dirty, \(summary.failed, privacy: .public) failing, \(summary.refused, privacy: .public) devices refused, \(summary.conflicts, privacy: .public) key changes refused"
        )
        return summary
    }

    /// Whether a query issued after `query` has already applied the user's list (`applied_gen` above the generation
    /// `query` was issued at), so `query`'s answer is older than the stored list. A dirty mark alone never supersedes
    /// an answer; a user with no tracking row has no newer list.
    static func isSuperseded(_ query: PendingQuery, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .found(let record) = try TrackedUserStore.user(query.nid, in: txn), case .covering(let applied) = record.applied else {
            return false
        }
        return applied > query.generation
    }

    /// Validates and stores one listed device.
    private static func store(
        _ decoded: Decoded<DeviceKeysObject>, id: DeviceId, owner: PendingQuery, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> DeviceOutcome {
        guard case .valid(let object, _) = decoded else {
            // The user and device are named so the account's own exported log tells which device gets no keys and why;
            // a device's keys carry no message content.
            Log.crypto.notice(
                "device \(LoggedIdentifier.device(id.rawValue), privacy: .public) of \(owner.user.rawValue, privacy: .public) gets no room keys: its keys don't check out (its listing does not decode, \(Self.decodingFailure(decoded), privacy: .public))"
            )
            return .refused(.malformed)
        }
        switch DeviceKeysValidation.validate(object, listedAs: owner.user, device: id) {
        case .failure(let rejection):
            Log.crypto.notice(
                "device \(LoggedIdentifier.device(id.rawValue), privacy: .public) of \(owner.user.rawValue, privacy: .public) gets no room keys: its keys don't check out (\(rejection.words, privacy: .public); check \(rejection.name, privacy: .public))"
            )
            return .refused(ListingRefusal(rejection))
        case .success(let device):
            switch try DeviceStore.upsertListed(device, user: owner.nid, in: &txn) {
            case .inserted, .unchanged, .relisted: return .stored
            case .replacedAfterDeletion:
                Log.crypto.notice(
                    "device \(LoggedIdentifier.device(id.rawValue), privacy: .public) of \(owner.user.rawValue, privacy: .public) was listed again with new keys after it was gone; it is a new device under the same ID"
                )
                return .stored
            case .keysChanged:
                Log.crypto.notice(
                    "device \(LoggedIdentifier.device(id.rawValue), privacy: .public) of \(owner.user.rawValue, privacy: .public) gets no room keys: the server lists new keys for it while it is still listed (C64)"
                )
                return .conflict
            }
        }
    }
}

extension DeviceQueryApplication {
    /// Why a listing did not decode, by the failing field's path and the kind of failure: names of JSON members only,
    /// never a value.
    static func decodingFailure(_ decoded: Decoded<DeviceKeysObject>) -> String {
        switch decoded {
        case .valid: "none"
        case .unrecognized: "unrecognized"
        case .malformed(_, let error):
            "at /\(error.path.map(Self.component).joined(separator: "/")): \(Self.failure(error.failure))"
        }
    }

    /// A path component as written in the log.
    private static func component(_ component: JSONPathComponent) -> String {
        switch component {
        case .key(let key): key.rawValue
        case .index(let index): String(index)
        }
    }

    /// A decoding failure's kind as written in the log.
    private static func failure(_ failure: JSONDecodingFailure) -> String {
        switch failure {
        case .missingKey: "missing"
        case .typeMismatch(let expected, let found): "expected \(expected), found \(found)"
        case .invalidNumber: "invalid number"
        case .numberOutOfRange: "number out of range"
        case .depthLimitExceeded: "nested too deeply"
        case .constraint(let violation): violation.rule
        case .unrecognized: "unrecognized"
        }
    }
}

/// What one response did, for logs and tests.
package struct DeviceQuerySummary: Sendable, Equatable {
    /// Users now fresh.
    package var fresh = 0
    /// Users marked dirty while the query was in flight.
    package var stillDirty = 0
    /// Users whose server failed.
    package var failed = 0
    /// Devices stored or confirmed.
    package var stored = 0
    /// Devices refused (malformed or failing validation).
    package var refused = 0
    /// Known devices listed with other keys.
    package var conflicts = 0
    /// Sessions whose pending sender evidence the listed devices resolved (EI 1.16 step 4).
    package var upgradedEvidence = 0

    /// An empty summary.
    package init() {}

    /// Counts one device outcome.
    fileprivate mutating func add(_ outcome: DeviceOutcome) {
        switch outcome {
        case .stored: stored += 1
        case .refused: refused += 1
        case .conflict: conflicts += 1
        }
    }
}

/// What happened to one listed device.
private enum DeviceOutcome {
    /// Stored, or confirmed unchanged.
    case stored
    /// Malformed or failed validation, and why.
    case refused(ListingRefusal)
    /// A known device ID with other keys.
    case conflict
}
