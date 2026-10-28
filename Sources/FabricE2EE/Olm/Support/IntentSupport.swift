package import FabricAPI
package import FabricCore
internal import FabricJSON
internal import FabricStore
internal import FabricWork

/// The device this store belongs to: the user, the device ID and the account key its requests are sent for.
///
/// Every E2EE intent kind and `CryptoIngest` take it: Olm payloads name the user and device, key uploads sign
/// with the device ID, and requests go out under the account's `RequestScope`.
package struct OwnDevice: Sendable, Hashable {
    /// The account's user.
    package let user: UserId
    /// This device.
    package let device: DeviceId
    /// The account whose credentials and homeserver requests use.
    package let account: AccountKey

    /// The device from its parts.
    package init(user: UserId, device: DeviceId, account: AccountKey) {
        self.user = user
        self.device = device
        self.account = account
    }

    /// The scope of the account's requests.
    package var scope: RequestScope { .account(account) }
}

/// The readiness conditions outbound crypto waits on outside the store (EI 1.7, backbone 4.4): the custody
/// mirror and the identity gate. FabricRuntime implements it over FabricAccount's `CustodyMirror` and the
/// gate column of `identity_binding`; FabricE2EE cannot import FabricAccount (both sit at layer 4), so the
/// contract is declared here at the lowest consuming level (backbone G2).
///
/// Both waits are readiness waits: they write nothing, never park, and are simply repeated by whichever owner
/// resumes the step (attack R3-INTEGRITY-11).
///
/// ```swift
/// // before a step that would produce outbound crypto output (Olm encryption, key generation):
/// await custody.awaitOutboundAllowed()
/// // before the request that carries output committed at watermark w:
/// guard case .mirrored = await custody.awaitMirrored(w) else { throw .classified(.ownershipLost) }
/// ```
package protocol OutboundCustody: Sendable {
    /// Returns once outbound crypto may be produced: the identity gate is confirmed for this boot session and
    /// the custody mirror is writable.
    func awaitOutboundAllowed() async
    /// Returns once the Keychain mirror records `watermark` or more, or why it never will in this process.
    func awaitMirrored(_ watermark: CustodyWatermark) async -> MirrorReadiness
}

/// How a wait for the custody mirror ended.
package enum MirrorReadiness: Sendable, Equatable {
    /// The Keychain records the watermark: the output may leave the process.
    case mirrored
    /// This process no longer owns the store (the lease ended): it must issue nothing.
    case leaseEnded
    /// The waiting task was cancelled.
    case cancelled
}

/// Remote failures of E2EE intent steps, from the coordinator's typed failure (backbone 5.1, 4.6).
extension RemoteFailure {
    /// The failure of a request that failed with `failure`. A definitive rejection carries the server's code
    /// for the kind's `interpret`; an interactive-auth challenge, which no E2EE request here can satisfy, is
    /// permanent; a locked or suspended account parks the intent `accountRestricted` (CR-W0-17); a cancellation
    /// is an unknown outcome, retried with the same bytes.
    init(e2ee failure: NetworkFailure) {
        switch failure {
        case .rejected(let kind, _):
            self = kind.errorCode.map(RemoteFailure.rejected) ?? .classified(.permanent)
        case .interactiveAuthRequired:
            self = .classified(.permanent)
        case .authentication(.accountRestricted):
            self = .needsUser(.accountRestricted)
        case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .protocolViolation, .cancelled,
            .localFault:
            self = .classified(failure.failureClass ?? .outcomeUnknown)
        }
    }

    /// The failure of a custody wait that ended without the mirror: the process no longer owns the store, or
    /// its task was cancelled; either way the step issues nothing and the next owner repeats it.
    init(custody readiness: MirrorReadiness) {
        self = .classified(.ownershipLost)
    }
}

/// Error kinds as the codes intents record.
extension MatrixErrorKind {
    /// The kind's code, when it has one.
    fileprivate var errorCode: ErrorCode? {
        switch self {
        case .unrecognizedCode(let code): code
        default: specCode.flatMap { try? ErrorCode($0) }
        }
    }
}

/// Where a crash point that asks to fail turns into a thrown failure inside a transaction (backbone 11, EI 4.3).
enum CrashSite {
    /// Reaches `point`; an armed `fail` rule throws a `storeInvariant` constraint naming the point, which rolls
    /// the enclosing transaction back like any failure, and an armed `terminate` rule kills the process.
    static func reach(_ point: CrashPoint) throws(StoreFailure) {
        guard case .fail = point.reach() else {
            return
        }
        throw .constraint(ConstraintName(kind: .storeInvariant, detail: "injected failure at \(point.text)"))
    }
}

/// The custody watermark as a payload member (`{"w": n}` inside intent payloads).
extension CustodyWatermark {
    /// The value as a JSON number.
    var json: JSONValue { .number(JSONNumber(Int64(clamping: value))) }

    /// Decodes a watermark stored by `json`.
    init(payload view: JSONView) throws(JSONDecodingError) {
        let raw = try view.int64()
        guard let value = UInt64(exactly: raw) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.watermark.negative")))
        }
        self.init(value)
    }
}
