internal import FabricCore
internal import FabricStore
internal import FabricWork

/// Where this device's keys stand on their way to the server, as a signature over them needs to know (EI 1.12: a server
/// that holds no keys for the device refuses a signature of it). Read from `olm_account.device_keys_state` and the one
/// `e2ee.uploadKeys` intent (`UploadKeysPayload.key`), in the step's transaction or on a snapshot.
///
/// ```swift
/// switch try DeviceKeysUpload.standing(in: txn) {
/// case .published: ...    // sign now
/// case .inFlight: ...     // wait for the upload's record
/// case .stalled, .noAccount: ...   // nothing in this lease publishes them
/// }
/// ```
enum DeviceKeysUpload: Sendable, Equatable {
    /// The server confirmed the upload that carried them.
    case published
    /// Not published yet, and a live `e2ee.uploadKeys` intent (pending, awaiting observation or parked) may still
    /// publish them; its retries are the kind's (`mustSucceed`).
    case inFlight
    /// Not published, and no live upload holds the key: the last one failed for good (a rejection is broken local
    /// state, `UploadKeysKind.interpret`) or was cancelled, so nothing in this lease publishes them. The next
    /// acquisition's `deviceKeysPublished` evaluation asks for a new upload.
    case stalled
    /// The store holds no Olm account.
    case noAccount

    /// The standing inside the step's transaction.
    static func standing(in txn: borrowing WriteTransaction) throws(StoreFailure) -> DeviceKeysUpload {
        switch try OlmAccountStore.deviceKeysState(in: txn) {
        case .confirmedAbsent: .noAccount
        case .found(.published): .published
        case .found(.unpublished), .found(.uploading):
            try IntentRecords.liveHolder(of: UploadKeysPayload.key, in: txn) == nil ? .stalled : .inFlight
        }
    }

    /// The standing on a reader snapshot.
    static func standing(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> DeviceKeysUpload {
        switch try OlmAccountStore.deviceKeysState(in: snapshot) {
        case .confirmedAbsent: .noAccount
        case .found(.published): .published
        case .found(.unpublished), .found(.uploading):
            try IntentRecords.liveHolder(of: UploadKeysPayload.key, in: snapshot) == nil ? .stalled : .inFlight
        }
    }
}
