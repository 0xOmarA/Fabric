package import FabricMCPRelay

/// A source of client connections (agent access 3.4): the agent's is the Mach service (`XPCAccessListener`), the test
/// host's a loopback port (`HostAccessListener`).
package protocol MCPListener: Sendable {
    /// Connections as they arrive, already past the transport's peer requirement; ends when the listener stops.
    func connections() -> AsyncStream<any MCPConnection>
}

/// One connection: framed lines in both directions and the measured peer (agent access 3.4).
package protocol MCPConnection: Sendable {
    /// Inbound frames in order, the hello first; finishes when the peer goes away or the measured client exits.
    var frames: AsyncStream<BridgeFrame> { get }
    /// Who is on the other end, measured by the transport from the kernel, cross-checked against the hello's
    /// `parent` only (3.5). Nothing else the peer sends is read.
    func peer(for hello: BridgeHello) async -> PeerMeasurement
    /// Sends one frame; throws once the peer has gone or stopped reading.
    func send(_ frame: AgentFrame) async throws(ConnectionClosed)
    /// Closes with a reason the bridge turns into a fixed stderr line.
    func close(_ reason: CloseReason) async
}

/// The peer went away, or stopped reading past the outbound queue bound (12.2).
package struct ConnectionClosed: Error, Sendable, Hashable {
    /// The error.
    package init() {}
}
