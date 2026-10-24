internal import FabricCore
internal import FabricMCPRelay
internal import Foundation
internal import os

/// `FabricHost --mcp-relay --port <port> --client-identity <name> [--claude-channel]` (agent access 3.10): the
/// shipped `RelayPump` over this process's stdio, with the loopback upstream in place of the Mach service. It is what
/// the Python SDK starts as its stdio server, so the third-party client drives the shipped pump, framing, retain
/// journal and replay.
enum RelayHost {
    /// Pumps until stdin ends, the agent closes, or no agent comes back; answers the exit status.
    static func run(_ options: RelayHostOptions) async -> Int32 {
        let upstream = LoopbackRelayUpstream(port: options.port, preamble: HostRelayPreamble(clientName: options.clientName))
        let pump = RelayPump(
            upstream: upstream, terminal: StandardStreams(), files: RefusingRelayFiles(), clock: SystemRelayClock(),
            limits: .standard, mode: options.mode, parent: getppid(), relay: RelayIdentity.random())
        Log.agentAccess.info("test relay started")
        let exit = await pump.run()
        Log.agentAccess.info("test relay stopped")
        return exit.status
    }
}

/// The options of `--mcp-relay`.
struct RelayHostOptions: Sendable, Hashable {
    /// The access listener's port.
    let port: UInt16
    /// The test identity.
    let clientName: String
    /// The configured entry.
    let mode: RelayMode
}

/// File access of the test relay until file transfers are wired (W12.7's `fixture_upload` drives them): every stat and
/// read is refused as not permitted.
struct RefusingRelayFiles: RelayFiles {
    /// Refuses.
    func stat(_ path: String) -> FileStatAnswer {
        .refused(.notPermitted)
    }

    /// Refuses.
    func read(_ path: String, expected: FileStat, maxBytes: Int64, chunkBytes: Int) -> AsyncStream<FileReadPart> {
        AsyncStream { continuation in
            continuation.yield(.refused(.notPermitted))
            continuation.finish()
        }
    }
}
