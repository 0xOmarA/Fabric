internal import FabricCore
internal import FabricJSON
internal import Foundation

/// One `FabricHost` process from start to exit (PN 4.4): one `HostMember` on the process's platform
/// (`HostPlatform.process`), whose control lines come from standard input, the lifeline whose end quits the host so a
/// test process that dies takes its hosts with it, whose `SIGTERM` stops it, and whose end exits the process.
enum HostProcess {
    /// Runs the host of `options` until it quits; returns its exit status when it could not start (the process exits
    /// with `EXIT_SUCCESS` once a started host ended).
    static func run(_ options: HostOptions, output: HostOutput) async -> Int32 {
        let member: HostMember
        do throws(HostStartFailure) {
            member = try await HostMember.start(options, platform: .process(options, output: output), output: output)
        } catch {
            output.event("failed", JSONObject(members: [JSONObject.Member(key: "reason", value: .string(String(describing: error)))]))
            return EX_SOFTWARE
        }
        _ = await member.run()
        return EXIT_SUCCESS
    }
}
