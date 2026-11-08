internal import FabricCore
internal import FabricJSON
internal import FabricMCP
internal import FabricMCPTesting
internal import Foundation
internal import os

/// `FabricHost --mcp-protocol-only --access-port <port>` (agent access 17.3, W12.10's host mode): the protocol layer
/// served by `MCPServer` over `HostAccessListener` with the protocol-only handler, so the SDK drives FabricMCP and the
/// shipped relay through the real framing before the server exists. It writes `accessListening` once the port is
/// bound and runs until stdin closes (the harness's lifeline) or `SIGTERM`. It runs no runtime and no clock, so its tasks
/// are untracked and its waits are the outside world's: the loopback sockets and stdin.
enum ProtocolOnlyHost {
    /// Serves until stdin ends; answers the exit status.
    static func run(port: UInt16, output: HostOutput) async -> Int32 {
        let listener: HostAccessListener
        do {
            listener = try HostAccessListener(port: .fixed(port))
            _ = try await listener.start()
        } catch {
            output.event("failed", ["reason": .string("cannot listen on the access port")])
            return EX_UNAVAILABLE
        }
        let server = MCPServer(listener: listener, handler: ProtocolOnlyHandler())
        output.event("accessListening", ["port": .number(JSONNumber(Int64(port)))])
        Log.agentAccess.info("protocol-only host listening")
        await withTrackedTaskGroup(in: .untracked, of: Void.self) { group in
            group.addTask("host.mcpServer") { await server.run() }
            group.addTask("host.stdinEnd") { await Self.untilStdinCloses() }
            _ = await group.next()
            group.cancelAll()
        }
        return 0
    }

    /// Returns when stdin reaches its end.
    private static func untilStdinCloses() async {
        let streams = StandardInputEnd()
        await streams.wait()
    }
}

/// Waits for the end of stdin on a dispatch thread: an external wait (backbone 3.7), the outside world's.
private struct StandardInputEnd {
    /// Waits until `availableData` answers empty.
    func wait() async {
        await ExternalWait.wait(on: "host.stdinEnd") { (resumer: TrackedResumer<Void, Never>) in
            DispatchQueue(label: "fabric-host.stdin-end").async {
                while !FileHandle.standardInput.availableData.isEmpty {}
                _ = resumer.resume(returning: ())
            }
        }
    }
}
