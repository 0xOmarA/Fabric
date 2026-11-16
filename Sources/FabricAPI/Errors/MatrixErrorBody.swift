package import FabricCore
package import FabricJSON

/// A server-requested delay; never zero by default.
package enum RetryDelay: Sendable, Hashable {
    /// From `Retry-After` (delta seconds, or an HTTP date converted against the response's own `Date`
    /// header).
    case header(Duration)
    /// From the deprecated `retry_after_ms`.
    case body(Duration)
    /// The server gave none; policy uses 5 s (backbone 4.6).
    case notGiven

    /// The delay as the optional the failure classes carry.
    package var duration: Duration? {
        switch self {
        case .header(let duration), .body(let duration): duration
        case .notGiven: nil
        }
    }
}

/// The human-readable `error` string of a Matrix error. Server text: private, never shown raw in UI errors,
/// which are built from the typed case (C63).
package typealias ServerMessage = UserText

/// A backup version identifier (`version` of the key backup endpoints): an opaque, server-assigned string,
/// non-empty and without NUL.
package struct BackupVersionID: ByteIdentified, JSONCodable {
    /// The version text.
    package let rawValue: String

    /// Validates a backup version.
    package init(_ rawValue: String) throws(IdentifierError) {
        guard !rawValue.isEmpty else {
            throw .empty
        }
        guard !rawValue.utf8.contains(0) else {
            throw .containsNul
        }
        self.rawValue = rawValue
    }

    /// Decodes a backup version from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        let text = try json.string()
        do {
            self = try BackupVersionID(text)
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "identifier.backupVersion.\(error)")))
        }
    }
}

/// A Matrix error body: the typed kind, the human-readable message and every other member verbatim.
///
/// The kind is read from `errcode` and the members its code defines; the remaining members stay in
/// `extensions` so nothing the server said is lost, and re-encoding gives the body back.
package struct MatrixErrorBody: Sendable, Equatable {
    /// The typed error.
    package let kind: MatrixErrorKind
    /// The `error` member, when present.
    package let message: ServerMessage?
    /// The members other than `errcode` and `error`.
    package let extensions: JSONObject
    /// The `errcode` text as received.
    package let errcode: ErrorCode

    /// Reads an error body. `retryAfterHeader` is the delay of the response's `Retry-After` header; the
    /// longer of it and `retry_after_ms` is the error's delay. A body without a valid `errcode` fails with the missing key.
    package init(json: JSONView, retryAfterHeader: Duration? = nil) throws(JSONDecodingError) {
        errcode = try json.decode(ErrorCode.self, at: "errcode")
        message = try json.decodeOptional(ServerMessage.self, at: "error")
        extensions = try json.unmodelledMembers(except: ["errcode", "error"])
        kind = try MatrixErrorKind(code: errcode, members: json, retryAfterHeader: retryAfterHeader)
    }

    /// The body as received: `errcode`, `error`, then the other members.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "errcode", value: errcode.jsonValue()),
                message.map { JSONObject.Member(key: "error", value: $0.jsonValue()) },
            ], extensions: extensions)
    }
}

/// Reading the typed kind of an error from its code and members.
extension MatrixErrorKind {
    /// The kind of `code`, with the payload its members define. A code the specification does not define
    /// becomes `unrecognizedCode`; a payload member that is missing or malformed never fails the error:
    /// `soft_logout` defaults to the spec's `false`, a missing delay is `notGiven`, a resource limit's missing
    /// `admin_contact` and a user limit's unusable `info_uri` are absent and its `can_upgrade` defaults to `false`.
    package init(
        code: ErrorCode, members: JSONView, retryAfterHeader: Duration?
    ) throws(JSONDecodingError) {
        switch code.rawValue {
        case "M_UNKNOWN_TOKEN":
            let soft = try members.decodeOptional(Bool.self, at: "soft_logout")
            self = .unknownToken(soft == true ? .soft : .hard)
        case "M_LIMIT_EXCEEDED":
            let milliseconds = try members.decodeOptional(Int64.self, at: "retry_after_ms").map(WireNumber.integer)
            self = .limitExceeded(retryAfter: Self.delay(header: retryAfterHeader, milliseconds: milliseconds))
        case "M_RESOURCE_LIMIT_EXCEEDED":
            self = .resourceLimitExceeded(ResourceLimit(members: members))
        case "M_USER_LIMIT_EXCEEDED":
            self = .userLimitExceeded(UserLimit(members: members))
        case "M_INCOMPATIBLE_ROOM_VERSION":
            let version = try members.decodeOptional(RoomVersionId.self, at: "room_version")
            self = version.map(MatrixErrorKind.incompatibleRoomVersion) ?? .unrecognizedCode(code)
        case "M_WRONG_ROOM_KEYS_VERSION":
            let version = try members.decodeOptional(BackupVersionID.self, at: "current_version")
            self = version.map { MatrixErrorKind.wrongRoomKeysVersion(current: $0) } ?? .unrecognizedCode(code)
        default:
            self = Self.payloadFree(code: code.rawValue) ?? .unrecognizedCode(code)
        }
    }

    /// The delay a rate-limit error asks for: the longer of the header and the body when the server sent both, so a
    /// retry never goes sooner than either told (Synapse's header is the body rounded up to whole seconds, so the header);
    /// else whichever it sent; else none was given.
    private static func delay(header: Duration?, milliseconds: Int64?) -> RetryDelay {
        let body: Duration? = milliseconds.flatMap { $0 >= 0 ? .milliseconds($0) : nil }
        switch (header, body) {
        case (.some(let header), .some(let body)): return body > header ? .body(body) : .header(header)
        case (.some(let header), .none): return .header(header)
        case (.none, .some(let body)): return .body(body)
        case (.none, .none): return .notGiven
        }
    }
}

/// Whether a code is the specification's. A code it does not define is a server's own text: the user's homeserver
/// passes on what a remote server answered (a profile on another server, its room directory, a join through it), so
/// that server chose every byte of it.
extension MatrixErrorKind {
    /// The codes of the specification that carry a payload, which `payloadFree(code:)` leaves out: the codes the
    /// `switch` of `init(code:members:retryAfterHeader:)` above reads members for.
    private static let codesWithPayload: Set<String> = [
        "M_UNKNOWN_TOKEN", "M_LIMIT_EXCEEDED", "M_RESOURCE_LIMIT_EXCEEDED", "M_USER_LIMIT_EXCEEDED", "M_INCOMPATIBLE_ROOM_VERSION",
        "M_WRONG_ROOM_KEYS_VERSION",
    ]

    /// Whether the specification defines `code`.
    package static func definesCode(_ code: String) -> Bool {
        payloadFree(code: code) != nil || codesWithPayload.contains(code)
    }
}
