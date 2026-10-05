package import FabricCore
internal import FabricJSON

/// The sending device of a decrypted event as recorded at decryption (EI 1.5 `sender_evidence`, 1.20, 1.23).
///
/// JSON form: the `SenderEvidence` form, plus `"owner": user` when the session belongs to another user than the
/// event's sender (a bridge encrypting for its users), whose device is cross-signed by that owner.
package struct RecordedSender: Sendable, Hashable {
    /// The creating device's keys.
    package let evidence: SenderEvidence
    /// Whose device it is relative to the event's sender.
    package let binding: SenderBinding

    /// A recorded sender from its parts.
    package init(evidence: SenderEvidence, binding: SenderBinding) {
        self.evidence = evidence
        self.binding = binding
    }

    /// Decodes the JSON form.
    init(json: JSONView) throws(JSONDecodingError) {
        evidence = try SenderEvidence(json: json)
        binding =
            switch json["owner"] {
            case .some(let owner): .otherUsersDevice(try owner.decode(UserId.self))
            case .none: .eventSender
            }
    }

    /// Encodes the JSON form.
    func jsonValue() -> JSONValue {
        guard case .object(var object) = evidence.jsonValue() else {
            return evidence.jsonValue()
        }
        if case .otherUsersDevice(let owner) = binding {
            object["owner"] = owner.jsonValue()
        }
        return .object(object)
    }
}

/// Whose device created the session of a decrypted event.
package enum SenderBinding: Sendable, Hashable {
    /// A device of the event's sender.
    case eventSender
    /// A device of another user, cross-signed by that user: shown with the spec's warning (spec lines 81 to 91).
    case otherUsersDevice(UserId)
}
