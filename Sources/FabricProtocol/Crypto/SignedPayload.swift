package import FabricJSON

/// The bytes a signature over a Matrix JSON object covers (backbone 8.4).
///
/// The object is canonicalised from the bytes it was received in, minus its top-level `signatures` and
/// `unsigned`, never from a typed model, so a member Fabric does not understand stays covered and a
/// signature by a client that added one still verifies. An object Fabric builds itself has no received
/// bytes and is canonicalised from its JSON form instead.
package enum SignedPayload {
    /// The members no signature covers.
    private static let uncovered: [JSONKey] = ["signatures", "unsigned"]

    /// The canonical bytes to verify or sign.
    ///
    /// Duplicate keys and repaired strings in received bytes fail with `.untrustworthy`, because a
    /// signature over such an object cannot be trusted; they are not repaired.
    package static func canonicalBytes(
        received: RawJSON?, built: @autoclosure () -> JSONValue
    ) throws(SignedPayloadError) -> [UInt8] {
        guard let received else {
            return try canonicalBytes(of: built())
        }
        let document: JSONDocument
        do {
            document = try received.document()
        } catch {
            throw .unreadable(error)
        }
        do {
            return try CanonicalJSON.encode(document.root, strictness: .strict, excludingTopLevelKeys: uncovered)
        } catch {
            throw .untrustworthy(error)
        }
    }

    /// The canonical bytes of a value Fabric built.
    private static func canonicalBytes(of value: JSONValue) throws(SignedPayloadError) -> [UInt8] {
        guard case .object(var object) = value else {
            throw .notAnObject
        }
        for key in uncovered {
            object[key] = nil
        }
        do {
            return try CanonicalJSON.encode(.object(object))
        } catch {
            throw .untrustworthy(error)
        }
    }
}

/// Why the bytes a signature covers could not be produced.
package enum SignedPayloadError: Error, Sendable, Equatable {
    /// The received bytes are not a JSON document.
    case unreadable(JSONParseError)
    /// The value has no canonical form, or has duplicate keys or repaired strings.
    case untrustworthy(CanonicalJSONError)
    /// The value is not a JSON object.
    case notAnObject
}
