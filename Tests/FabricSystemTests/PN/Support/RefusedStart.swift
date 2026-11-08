import FabricJSON
import FabricTestHarness
import Foundation

/// How a host ended that a test expected to refuse its start (PN 1.2: a second app copy on a root whose `app.lock` is
/// held exits without owning anything).
enum HostStart: Sendable, Equatable {
    /// It wrote `failed` with these reasons and exited with this status before it was ready.
    case refused(reasons: [String], exit: ProcessExit)
    /// It wrote `ready`, so nothing refused it; the test quit it.
    case started
}

extension ProcessRig {
    /// Starts a host of `role` on the rig's root that the test expects to refuse its start, and returns how its start
    /// ended. The host runs on a manual clock, so an app's `app.lock` retries end at once (`HostTime.appLockRetry`), and
    /// stays outside the rig's timeline and the rig's host count: a refused start never becomes a member, and one that
    /// starts is quit at once. A refused host's output ends with its exit, so nothing here waits on time.
    func start(expectingRefusal role: HostRoleArgument) async throws -> HostStart {
        let host = try SystemHost.spawn(
            role: role, root: root, center: center, folder: folder, name: "fabric-host-refused-\(role.rawValue)", crashPoints: [],
            arguments: ["--clock", "manual"], binary: binary)
        do {
            _ = try await host.channel.waitForEvent(named: "ready")
        } catch {
            let reasons = host.channel.events(named: "failed").compactMap { try? $0.data.decode(String.self, at: "reason") }
            return .refused(reasons: reasons, exit: try await host.controller.process.waitForExit())
        }
        try await host.quit()
        return .started
    }
}
