internal import FabricCore
package import FabricCrypto
package import FabricProtocol
package import FabricStore

/// Why an event cannot be read now (EI 1.20; backbone 5.5: a closed enum with `unknown` last).
///
/// Computed by `UTDClassifier` from stored facts only and recorded in `undecryptable` (`reason` and
/// `reason_detail`). Only definitive outcomes are recorded: a storage failure rolls the room back and is never
/// written as a reason (element-web#14174). `sentBeforeThisDevice`, `sentBeforeJoin` and
/// `withheld(.historyNotShared)` are expected and render as a neutral row; the others render as errors with a
/// "why" panel (element-meta#2449).
package enum UndecryptableReason: Sendable, Hashable {
    /// The session is unknown and the event is newer than this device and our join.
    case keyNotYetReceived
    /// The event predates this device (`device_since`) and no copy of its session is held.
    case sentBeforeThisDevice
    /// We were not joined when it was sent, or history visibility excluded us.
    case sentBeforeJoin
    /// The sender withheld the key with this code.
    case withheld(WithheldCode)
    /// A trusted backup exists; a fetch for this session is pending.
    case awaitingBackup
    /// The backup copy of the session was found but cannot be used.
    case backupCopyUnusable(BackupImportFailure)
    /// The held copy starts after this event's index.
    case ratchetedPastIndex(firstKnown: MessageIndex)
    /// The sender device's Olm channel to us failed recently; repair is running (EI 1.15).
    case olmChannelBroken
    /// Another event already used this session index.
    case duplicateIndex
    /// The ciphertext or the decrypted payload failed validation.
    case invalid(DecryptionInvalidity)
    /// Not `m.megolm.v1.aes-sha2`.
    case unsupportedAlgorithm(EncryptionAlgorithm)
    /// This reason, while this device asks its own other devices for the key (EI 1.22): a request is pending or sent and
    /// its intent still waits for the answer. Never classified or stored: `DecryptedPayloadReader` reads it over the
    /// stored reason, which the window shows again once the asking ends (`KeyRequestStore.asking`).
    indirect case askingOtherDevices(UndecryptableReason)
    /// None of the above can be established from the data held.
    case unknown
}

extension UndecryptableReason {
    /// Whether another own device's answer to a key request can cure this reason, so a request is opened for it
    /// (`KeyRequests`): a key not received yet, history from before this device, and a held copy that starts too late.
    package var askable: Bool {
        switch self {
        case .keyNotYetReceived, .sentBeforeThisDevice, .ratchetedPastIndex: true
        case .sentBeforeJoin, .withheld, .awaitingBackup, .backupCopyUnusable, .olmChannelBroken, .duplicateIndex, .invalid,
            .unsupportedAlgorithm, .askingOtherDevices, .unknown:
            false
        }
    }
}

extension UndecryptableReason {
    /// Whether the sender's withheld notice names this recorded reason when the row is shown (`UndecryptableStore`): every
    /// reason of a message that waits for its key. A held copy that starts too late, a replayed or damaged message and an
    /// unknown algorithm keep their own reason, which says more than the notice.
    var namedByWithheldNotice: Bool {
        switch self {
        case .keyNotYetReceived, .sentBeforeThisDevice, .sentBeforeJoin, .awaitingBackup, .backupCopyUnusable, .olmChannelBroken, .unknown: true
        case .withheld, .ratchetedPastIndex, .duplicateIndex, .invalid, .unsupportedAlgorithm, .askingOtherDevices: false
        }
    }
}

/// How a ciphertext or decrypted payload failed validation (EI 1.20).
package enum DecryptionInvalidity: Int64, Error, Sendable, Hashable, CaseIterable {
    /// The Megolm message bytes do not parse.
    case malformedCiphertext = 1
    /// The message signature does not verify with the session's signing key.
    case badSignature = 2
    /// The MAC check failed.
    case badMac = 3
    /// The MAC verified but the ciphertext does not decrypt.
    case badCiphertext = 4
    /// The plaintext is not an object with a string `type` and an object `content`.
    case notAnEvent = 5
    /// The payload's `room_id` is not the container room (element-web#22094).
    case roomMismatch = 6
    /// The session belongs to a different sender or device than the event claims.
    case senderMismatch = 7
    /// A Megolm event without `session_id`.
    case missingSessionId = 8
    /// Read-time result only. A sender we verified now has a different identity.
    case senderIdentityChanged = 9
}

/// How urgently a waiting event is re-decrypted when its key arrives (EI 1.5 `undecryptable.priority`, 1.20).
///
/// Code 2 (`summary`, the room list showing the event) is reserved: DC does not report it yet, so no row is
/// written with it; the order of the codes is the drain order.
package enum RedecryptPriority: Int64, PersistedCode, CaseIterable, Sendable, Comparable {
    /// The event's room is the one the app shows (`CommitContext.attention`).
    case focused = 1
    /// The event would notify (`NotificationRelevance`).
    case notifyCandidate = 3
    /// Everything else.
    case background = 4

    /// Orders by code: lower drains first.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// The stored form of a reason: `undecryptable.reason` and `reason_detail` (EI 1.5).
///
/// Codes are append-only. `ratchetedPastIndex` keeps its first index as four big-endian bytes, so SQLite's
/// blob order equals the index order and the waiting lookup can compare it with a copy's first index.
struct StoredReason: Sendable, Equatable {
    /// `reason`.
    let code: Int64
    /// `reason_detail`.
    let detail: [UInt8]?

    /// Code of `keyNotYetReceived`.
    static let keyNotYetReceivedCode: Int64 = 1
    /// Code of `ratchetedPastIndex`.
    static let ratchetedPastIndexCode: Int64 = 7

    /// The stored form of `reason`.
    init(_ reason: UndecryptableReason) {
        switch reason {
        case .keyNotYetReceived: (code, detail) = (Self.keyNotYetReceivedCode, nil)
        case .sentBeforeThisDevice: (code, detail) = (2, nil)
        case .sentBeforeJoin: (code, detail) = (3, nil)
        case .withheld(let withheld): (code, detail) = (4, Array(withheld.wireValue.utf8))
        case .awaitingBackup: (code, detail) = (5, nil)
        case .backupCopyUnusable(let failure): (code, detail) = (6, [UInt8(truncatingIfNeeded: failure.rawValue)])
        case .ratchetedPastIndex(let first): (code, detail) = (Self.ratchetedPastIndexCode, Self.indexBytes(first))
        case .olmChannelBroken: (code, detail) = (8, nil)
        case .duplicateIndex: (code, detail) = (9, nil)
        case .invalid(let invalidity): (code, detail) = (10, [UInt8(truncatingIfNeeded: invalidity.rawValue)])
        case .unsupportedAlgorithm(let algorithm): (code, detail) = (11, Array(algorithm.wireValue.utf8))
        case .askingOtherDevices(let stored): self = StoredReason(stored)
        case .unknown: (code, detail) = (12, nil)
        }
    }

    /// A stored pair read back from a row.
    init(code: Int64, detail: [UInt8]?) {
        self.code = code
        self.detail = detail
    }

    /// The four big-endian bytes of `index`.
    static func indexBytes(_ index: MessageIndex) -> [UInt8] {
        (0..<4).reversed().map { UInt8(truncatingIfNeeded: index.value >> ($0 * 8)) }
    }

    /// The reason this pair stores; an unknown code or a detail that does not decode is `corruptRow`.
    func reason() throws(StoreFailure) -> UndecryptableReason {
        switch (code, detail) {
        case (1, _): return .keyNotYetReceived
        case (2, _): return .sentBeforeThisDevice
        case (3, _): return .sentBeforeJoin
        case (4, .some(let bytes)): return .withheld(WithheldCode(wireValue: String(decoding: bytes, as: UTF8.self)))
        case (5, _): return .awaitingBackup
        case (6, .some(let bytes)):
            guard let byte = bytes.first, bytes.count == 1, let failure = BackupImportFailure(rawValue: Int64(byte)) else {
                throw Self.corrupt
            }
            return .backupCopyUnusable(failure)
        case (7, .some(let bytes)):
            guard bytes.count == 4 else {
                throw Self.corrupt
            }
            return .ratchetedPastIndex(firstKnown: MessageIndex(bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }))
        case (8, _): return .olmChannelBroken
        case (9, _): return .duplicateIndex
        case (10, .some(let bytes)):
            guard let byte = bytes.first, bytes.count == 1, let invalidity = DecryptionInvalidity(rawValue: Int64(byte)) else {
                throw Self.corrupt
            }
            return .invalid(invalidity)
        case (11, .some(let bytes)): return .unsupportedAlgorithm(EncryptionAlgorithm(wireValue: String(decoding: bytes, as: UTF8.self)))
        case (12, _): return .unknown
        default: throw Self.corrupt
        }
    }

    /// The failure of a row whose reason does not decode.
    private static var corrupt: StoreFailure {
        .corruptRow(RowLocation(module: .e2ee, column: "undecryptable.reason", defect: .outOfRange))
    }
}
