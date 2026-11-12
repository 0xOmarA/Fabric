internal import FabricCore
internal import FabricJSON
internal import Foundation
internal import os

/// What `FabricHost` runs for its command line (backbone 1.5; PN 4.4), kept in the kit so the executable holds only its
/// entry point: parses the host's own command line (never `LaunchRole`, backbone 1.4.1) and runs one host until it
/// quits. A refused command line logs one `fault` and answers `EX_USAGE` before any runtime part exists.
///
/// ```swift
/// exit(await HostEntry.run(Array(CommandLine.arguments.dropFirst())))
/// ```
package enum HostEntry {
    /// Runs the host, relay or protocol-only host that `arguments` (without the executable's own path) name, on this
    /// process's standard streams and signals; answers the exit status.
    package static func run(_ arguments: [String]) async -> Int32 {
        let output = HostOutput()
        let launch: HostLaunch
        do {
            launch = try HostLaunch.parse(arguments)
        } catch {
            Log.launch.fault("FabricHost refused its command line: \(String(describing: error), privacy: .public)")
            output.event("failed", JSONObject(members: [JSONObject.Member(key: "reason", value: .string(String(describing: error)))]))
            return EX_USAGE
        }
        switch launch {
        case .runtime(let options):
            options.locale?.apply()
            return await HostProcess.run(options, output: output)
        case .relay(let options):
            return await RelayHost.run(options)
        case .protocolOnly(let port):
            return await ProtocolOnlyHost.run(port: port, output: output)
        }
    }
}
