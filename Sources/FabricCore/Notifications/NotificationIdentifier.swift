package import FabricJSON

/// A stable, collision-free identifier of one notification subject, handed to UserNotifications as is
/// (PN 1.7.10; carried by `CommandOrigin.notificationResponse`, backbone 4.3).
///
/// Format `fab1.<AccountKey>.<store tag>.<kind>.<subject>`, health notices `fab1.h.<...>`; PN defines the
/// subject encoding. Nids and digests only, so no Matrix identifier reaches the OS notification database.
package struct NotificationIdentifier: Sendable, Hashable, JSONCodable {
    /// The format version prefix every Fabric notification identifier starts with.
    package static let versionPrefix = "fab1."
    /// The prefix of health notices (PN 1.10.3).
    package static let healthPrefix = "fab1.h."

    /// The encoded identifier.
    package let rawValue: String

    /// Validates an identifier: it starts with `fab1.` and holds no NUL.
    package init(_ rawValue: String) throws(IdentifierError) {
        guard rawValue.utf8.starts(with: Self.versionPrefix.utf8), rawValue.utf8.count > Self.versionPrefix.utf8.count else {
            throw .invalidFormat
        }
        guard !rawValue.utf8.contains(0) else {
            throw .containsNul
        }
        self.rawValue = rawValue
    }

    /// Decodes an identifier from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try IdentifierDecoding.decode(json, kind: "notificationIdentifier") { text throws(IdentifierError) in
            try NotificationIdentifier(text)
        }
    }

    /// The account prefix `fab1.<AccountKey>.` that one account's reconciler owns.
    package static func accountPrefix(_ account: AccountKey) -> String {
        versionPrefix + account.rawValue + "."
    }

    /// Byte equality.
    package static func == (lhs: NotificationIdentifier, rhs: NotificationIdentifier) -> Bool {
        lhs.rawValue.utf8.elementsEqual(rhs.rawValue.utf8)
    }

    /// Hashes the text.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(rawValue)
    }

    /// The identifier as a JSON string.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }
}
