/// The name of one measured agent-access client (agent access 3.5; CR-W12-50): the first 16 bytes of SHA-256 over the
/// canonical JSON of its `ClientCode`, so the app and the agent name a client the same way without coordinating. It
/// keys grants, requests, operations, rate buckets and activity, and is logged `.private(mask: .hash)`.
package struct ClientKey: Sendable, Hashable {
    /// Exactly 16 bytes.
    package let bytes: [UInt8]

    /// Wraps 16 bytes; any other count is refused.
    package init(bytes: [UInt8]) throws(IdentifierError) {
        guard bytes.count == 16 else {
            throw .invalidFormat
        }
        self.bytes = bytes
    }

    /// The key of a SHA-256 digest: its first 16 bytes.
    package init(sha256Digest digest: some Sequence<UInt8>) {
        bytes = Array(digest.prefix(16))
    }

    /// Lower-case hex, the key's form in stored rows and origins.
    package var hex: String {
        Hexadecimal.encode(bytes)
    }
}
