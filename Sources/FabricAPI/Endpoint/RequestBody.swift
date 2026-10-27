package import FabricJSON
package import Foundation

/// One query item. Numbers and booleans are formatted by the generated endpoint code with integer and
/// literal conversions, never with a locale-aware formatter (C105), and the text is percent-encoded only
/// when the request target is rendered.
package struct QueryItem: Sendable, Hashable {
    /// The parameter name as the spec spells it.
    package let name: String
    /// The unencoded value.
    package let value: String

    /// An item with an already formatted value.
    package init(name: String, value: String) {
        self.name = name
        self.value = value
    }

    /// The item as `name=value` with both sides percent-encoded.
    package var encoded: String {
        PercentEncoding.encode(name) + "=" + PercentEncoding.encode(value)
    }
}

/// Request bodies. JSON is encoded once by FabricJSON so retries send identical bytes (backbone 8.3).
package enum RequestBody: Sendable, Hashable {
    /// No body.
    case none
    /// Compact JSON bytes.
    case json(EncodedJSON)
    /// `application/x-www-form-urlencoded`, for OAuth token, revocation and device endpoints.
    case form(FormBody)
    /// A staged file streamed with a known `Content-Length` (uploads only; `TransferSender`).
    case file(StagedFile)

    /// The `Content-Type` header value the body needs, if it needs one.
    package var contentType: ContentType {
        switch self {
        case .none: .absent
        case .json: .header("application/json")
        case .form: .header("application/x-www-form-urlencoded")
        case .file(let file): .header(file.contentType)
        }
    }

    /// The kind of the body without its bytes, the value `EndpointCatalog.bodyKind(of:)` records for every
    /// operation.
    package var kind: RequestBodyKind {
        switch self {
        case .none: .none
        case .json: .json
        case .form: .form
        case .file: .file
        }
    }
}

/// Which kind of body an operation sends, without the bytes, so the body rules of the specification can be
/// checked over every operation at once (every `POST` and `PUT` but the logout pair sends a JSON object,
/// client-server-api/_index.md:31-43).
package enum RequestBodyKind: Sendable, Hashable, CaseIterable {
    /// No body and no `Content-Type`.
    case none
    /// A JSON object.
    case json
    /// An `application/x-www-form-urlencoded` form.
    case form
    /// A staged file.
    case file
}

/// Whether a body carries a `Content-Type`.
package enum ContentType: Sendable, Hashable {
    /// The request has no body and sends no header.
    case absent
    /// The header value.
    case header(String)
}

/// JSON encoded to bytes once. Equality compares the bytes, so two requests are the same request exactly
/// when they send the same bytes.
package struct EncodedJSON: Sendable, Hashable {
    /// The compact UTF-8 bytes.
    package let bytes: [UInt8]

    /// Encodes `value` compactly.
    package init(_ value: JSONValue) {
        bytes = value.encoded()
    }
}

/// An `application/x-www-form-urlencoded` body: ordered fields, each name and value percent-encoded.
package struct FormBody: Sendable, Hashable {
    /// The fields in the order they are sent.
    package let fields: [QueryItem]

    /// A body of `fields`.
    package init(fields: [QueryItem]) {
        self.fields = fields
    }

    /// The bytes sent: `name=value` pairs joined by `&`.
    package var bytes: [UInt8] {
        Array(fields.map(\.encoded).joined(separator: "&").utf8)
    }
}

/// A file on disk that an upload streams from, with the length the `Content-Length` header states.
package struct StagedFile: Sendable, Hashable {
    /// The file.
    package let url: URL
    /// The exact byte count of the file, sent as `Content-Length`.
    package let byteCount: UInt64
    /// The MIME type of the bytes, sent as `Content-Type` (`application/octet-stream` when unknown).
    package let contentType: String

    /// A staged file of `byteCount` bytes.
    package init(url: URL, byteCount: UInt64, contentType: String = "application/octet-stream") {
        self.url = url
        self.byteCount = byteCount
        self.contentType = contentType
    }
}
