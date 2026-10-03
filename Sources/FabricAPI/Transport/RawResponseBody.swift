package import FabricJSON

/// The body of a response that is not decoded into a model by FabricAPI: the sync engine streams it with
/// `JSONStreamReader` (DC 6.3), so the endpoint hands the bytes over untouched, in memory or as the spill
/// file the transport wrote.
package struct RawResponseBody: Sendable {
    /// The body bytes.
    package let body: JSONBody

    /// Wraps the bytes of a response.
    package init(body: JSONBody) {
        self.body = body
    }
}
