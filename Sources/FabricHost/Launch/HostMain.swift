internal import FabricCore
internal import FabricJSON
internal import Foundation
internal import os

/// The entry point of `FabricHost`, the test-only headless runtime of the system suites (backbone 1.5; PN 4.4): parses
/// its own command line (never `LaunchRole`, backbone 1.4.1) and runs one host until it quits. A refused command line
/// logs one `fault` and exits with `EX_USAGE` before any runtime part exists.
@main
enum HostMain {
    /// Parses the options and runs the host.
    static func main() async {
        let output = HostOutput()
        let options: HostOptions
        do {
            options = try HostOptions.parse(Array(CommandLine.arguments.dropFirst()))
        } catch {
            Log.launch.fault("FabricHost refused its command line: \(String(describing: error), privacy: .public)")
            output.event("failed", JSONObject(members: [JSONObject.Member(key: "reason", value: .string(String(describing: error)))]))
            exit(EX_USAGE)
        }
        exit(await HostProcess.run(options, output: output))
    }
}
