package import FabricMCPRelay

/// The line that carried a request, as the bridge names it (agent access 3.2, 3.3, 6.3): the bridge's 16-byte identity
/// and the line's sequence number. It names a command whose call carries no `client_request_id`, so a line the bridge
/// replays after a reconnect names the same command; the handler reads it as bytes and never needs the relay's types.
package struct LineIdentity: Sendable, Hashable {
    /// The relay's 16 bytes followed by the sequence number's 8 bytes, big-endian.
    package let bytes: [UInt8]

    /// The identity of line `line` of the bridge `relay`.
    package init(relay: RelayIdentity, line: LineSequence) {
        bytes = Array(relay.bytes) + (0..<8).reversed().map { UInt8(truncatingIfNeeded: line.value >> (UInt64($0) * 8)) }
    }
}

extension ToolCall {
    /// The identity of the line that carried this call on `peer`'s connection.
    package func lineIdentity(on peer: PeerContext) -> LineIdentity {
        LineIdentity(relay: peer.relay, line: line)
    }
}
