package import FabricJSON

/// The `content` object of a received event, read in place (backbone 8.2, 8.3).
///
/// Envelopes do not interpret content: typed content models decode from `view`, and redaction, push
/// evaluation and signature checks read the same view, so no consumer works on a re-encoded copy. Two
/// contents are equal when their received bytes are equal.
///
/// ```swift
/// let body = try event.content.view.decode(String.self, at: "body")
/// ```
package struct EventContentView: Sendable, Equatable {
    /// The content object.
    package let view: JSONView

    /// Wraps `view`, which must be an object (every event schema types `content` as an object).
    package init(_ view: JSONView) throws(JSONDecodingError) {
        guard view.kind == .object else {
            throw JSONDecodingError(.typeMismatch(expected: .object, found: view.kind))
        }
        self.view = view
    }

    /// The exact bytes of the content.
    package var raw: RawJSON { view.raw }

    /// Equal when the received bytes are equal.
    package static func == (lhs: EventContentView, rhs: EventContentView) -> Bool {
        lhs.raw == rhs.raw
    }
}

/// Content objects decode from any object view.
extension EventContentView: JSONDecodable {
    /// Wraps an object view.
    package init(json: JSONView) throws(JSONDecodingError) {
        try self.init(json)
    }
}
