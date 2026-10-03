package import FabricJSON

/// An `m.key.verification.cancel`.
///
/// A cancellation must always be able to end a flow, so a missing or unreadable `code` does not make it
/// malformed; `code` keeps which of the three it was, and the member re-encodes exactly as received.
package struct VerificationCancel: Sendable, Hashable {
    /// The machine-readable cancellation code, as received.
    package var code: VerificationCancelCodeField
    /// A human-readable reason.
    package var reason: String?

    /// A cancellation with the member `code` as given.
    package init(code: VerificationCancelCodeField, reason: String? = nil) {
        self.code = code
        self.reason = reason
    }

    /// A cancellation with a readable `code`.
    package init(code: VerificationCancelCode, reason: String? = nil) {
        self.init(code: .present(code), reason: reason)
    }

    /// Reads the members; an absent or unreadable code is kept as such, never replaced.
    static func read(from fields: inout ContentFields) -> VerificationCancel {
        VerificationCancel(
            code: VerificationCancelCodeField.read(from: &fields),
            reason: fields.lenient("reason", as: String.self))
    }

    /// Writes the members.
    func write(into writer: inout ContentWriter) {
        code.write(into: &writer)
        writer.writeIfPresent("reason", reason)
    }
}

/// The `code` member of a cancellation as it was received: readable, missing, or present with a value that
/// is not a string.
///
/// The three cases keep a mistyped member's bytes instead of substituting a placeholder code, so a
/// cancellation that is forwarded or re-encoded carries what the sender wrote (backbone 8.3). Whoever acts
/// on the cancellation reads `resolved`.
package enum VerificationCancelCodeField: Sendable, Hashable {
    /// A string code, known or not.
    case present(VerificationCancelCode)
    /// The `code` member is missing.
    case absent
    /// The `code` member is present but is not a string; its bytes are kept.
    case invalid(RawJSON)

    /// The code to act on: a missing or unreadable code reads as `m.unknown`, so the flow still ends.
    package var resolved: VerificationCancelCode {
        switch self {
        case .present(let code): code
        case .absent, .invalid: .unknown("m.unknown")
        }
    }

    /// Reads the `code` member and takes it, whatever it holds.
    fileprivate static func read(from fields: inout ContentFields) -> VerificationCancelCodeField {
        guard let member = fields.member("code") else {
            return .absent
        }
        fields.take("code")
        guard let code = try? VerificationCancelCode(json: member) else {
            return .invalid(member.raw)
        }
        return .present(code)
    }

    /// Writes the member exactly as it was read; nothing for a missing code.
    fileprivate func write(into writer: inout ContentWriter) {
        switch self {
        case .present(let code): writer.write("code", code)
        case .absent: break
        case .invalid(let raw): writer.write("code", JSONValue.reparsed(raw))
        }
    }
}

/// The `code` of a verification cancellation.
package enum VerificationCancelCode: OpenStringEnum {
    /// `m.user`: the user cancelled.
    case user
    /// `m.timeout`: the flow timed out.
    case timeout
    /// `m.unknown_transaction`: no such flow.
    case unknownTransaction
    /// `m.unknown_method`: the method is not supported.
    case unknownMethod
    /// `m.unexpected_message`: a message arrived out of order.
    case unexpectedMessage
    /// `m.key_mismatch`: a key did not match.
    case keyMismatch
    /// `m.user_mismatch`: the user is not the expected one.
    case userMismatch
    /// `m.invalid_message`: a message was malformed.
    case invalidMessage
    /// `m.accepted`: another device accepted the request.
    case accepted
    /// `m.mismatched_commitment`: the hash commitment did not match.
    case mismatchedCommitment
    /// `m.mismatched_sas`: the short authentication strings did not match.
    case mismatchedSas
    /// A code Fabric does not know.
    case unknown(String)

    /// The known codes.
    package static var knownCases: [VerificationCancelCode] {
        [
            .user, .timeout, .unknownTransaction, .unknownMethod, .unexpectedMessage, .keyMismatch, .userMismatch,
            .invalidMessage, .accepted, .mismatchedCommitment, .mismatchedSas,
        ]
    }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .user: "m.user"
        case .timeout: "m.timeout"
        case .unknownTransaction: "m.unknown_transaction"
        case .unknownMethod: "m.unknown_method"
        case .unexpectedMessage: "m.unexpected_message"
        case .keyMismatch: "m.key_mismatch"
        case .userMismatch: "m.user_mismatch"
        case .invalidMessage: "m.invalid_message"
        case .accepted: "m.accepted"
        case .mismatchedCommitment: "m.mismatched_commitment"
        case .mismatchedSas: "m.mismatched_sas"
        case .unknown(let value): value
        }
    }
}
