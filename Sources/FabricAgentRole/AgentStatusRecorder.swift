internal import FabricCore
package import FabricNotify
package import FabricRuntime
internal import FabricStore
internal import Foundation

/// Writes the agent's status row to `agent.sqlite` (PN 1.10.2): the running build, the build on disk at the last check,
/// the pid, this process start's instance (16 random bytes), the phase and the permission last read.
///
/// The app's registrar accepts only a row of its own build in phase `running` with an instance it did not see before
/// its `register()` (PN 1.2.3 step 6), so the instance is drawn once per process and every phase rewrites the row.
///
/// ```swift
/// let recorder = AgentStatusRecorder(store: agentStore, build: running, presenter: presenter)
/// _ = await recorder.record(.running)
/// ```
package actor AgentStatusRecorder: AgentPhaseRecorder {
    /// `agent.sqlite`.
    private let store: AgentStatusStore
    /// The running build.
    private let build: BuildStamp
    /// Reads the one notification permission.
    private let presenter: any NotificationPresenter
    /// This process.
    private let pid: Int32
    /// This process start's instance.
    private let instance: [UInt8]
    /// The build found on disk at the last check (the running build until one was made).
    private var diskBuild: BuildStamp
    /// The phase last written.
    private var phase = AgentPhase.launching

    /// A recorder of this process's status for `build`.
    package init(store: AgentStatusStore, build: BuildStamp, presenter: any NotificationPresenter) {
        var generator = SystemRandomNumberGenerator()
        self.store = store
        self.build = build
        self.presenter = presenter
        pid = ProcessInfo.processInfo.processIdentifier
        instance = (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        diskBuild = build
    }

    /// Writes the row in `phase`.
    package func record(_ phase: AgentPhase) async -> StatusOutcome {
        self.phase = phase
        return await write()
    }

    /// Writes the row with the build found on disk.
    package func recordDiskBuild(_ build: BuildStamp) async {
        diskBuild = build
        _ = await write()
    }

    /// Writes the current row.
    private func write() async -> StatusOutcome {
        let authorization = await presenter.authorization()
        let status = AgentStatus(build: build, diskBuild: diskBuild, pid: pid, instance: instance, phase: phase.code, authorization: authorization)
        do {
            try await store.writeStatus(status)
            return .written
        } catch {
            return .failed(error)
        }
    }
}
