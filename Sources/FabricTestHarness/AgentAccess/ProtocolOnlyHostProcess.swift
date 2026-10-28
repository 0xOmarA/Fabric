package import Foundation

/// A `FabricHost --mcp-protocol-only` process (agent access 17.3): the protocol layer over the loopback listener with
/// the protocol-only handler, on a reserved port. It exits when its stdin closes, which is the harness's lifeline.
package struct ProtocolOnlyHostProcess: Sendable {
    /// The host process.
    package let peer: JSONLinePeer
    /// The access port.
    package let port: UInt16
    /// The host executable, which the SDK also starts as the relay.
    package let executable: URL

    /// Starts a host on a fresh port and waits until it listens; a lost port race is retried twice (ES 1.13.1).
    package static func start(executable: URL) async throws(HarnessFailure) -> ProtocolOnlyHostProcess {
        var lastFailure = HarnessFailure.portUnavailable(reason: "no attempt")
        for _ in 0..<3 {
            let port = try await PortReservation.reserve()
            let directory = try await HarnessPool.shared.allocateDirectory(suite: "protocol-host")
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let process = try ManagedProcess.launch(
                ProcessSpec(
                    name: "protocol-host", executable: executable, arguments: ["--mcp-protocol-only", "--access-port", String(port)],
                    environment: ["TMPDIR": directory.path(percentEncoded: false)],
                    logFile: directory.appending(path: "protocol-host.log", directoryHint: .notDirectory), input: .commands,
                    output: .lines))
            let peer = JSONLinePeer(process: process)
            do {
                _ = try await peer.waitForEvent(named: "accessListening", timeout: .seconds(30))
                return ProtocolOnlyHostProcess(peer: peer, port: port, executable: executable)
            } catch {
                lastFailure = error
                await peer.stop()
            }
        }
        throw lastFailure
    }

    /// The host's pid, for pausing it.
    package var processIdentifier: Int32 {
        peer.process.processIdentifier
    }

    /// Stops the host.
    package func stop() async {
        await peer.stop()
    }
}
