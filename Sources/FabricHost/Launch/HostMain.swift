internal import FabricHostKit
internal import Foundation

/// The entry point of `FabricHost`, the test-only headless runtime of the system suites (backbone 1.5; PN 4.4). Every
/// part of the host lives in the library FabricHostKit, so an in-process rig composes the same host without a process;
/// this executable only hands its command line to `HostEntry` and exits with the status it answers.
@main
enum HostMain {
    /// Runs the host of the command line and exits with its status.
    static func main() async {
        exit(await HostEntry.run(Array(CommandLine.arguments.dropFirst())))
    }
}
