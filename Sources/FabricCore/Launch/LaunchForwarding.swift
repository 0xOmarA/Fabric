internal import Foundation

/// The run settings a process passes on to a process LaunchServices or launchd starts, which inherits none of its
/// environment: the window-screen request (`WindowScreenRequest`) and the signpost switch (`SignpostSwitch`), each
/// only when it is set. A process started with `Process` inherits the whole environment and needs none of this.
///
/// ```swift
/// configuration.environment = LaunchForwarding.variables()
/// try Processes.tool("/usr/bin/open", ["-n"] + LaunchForwarding.openArguments() + [app.path()])
/// ```
nonisolated package enum LaunchForwarding {
    /// The settings of `environment` as variables for a child process.
    package static func variables(from environment: [String: String] = WindowScreenRequest.currentEnvironment()) -> [String: String] {
        WindowScreenRequest.forwarded(from: environment).merging(SignpostSwitch.forwarded(from: environment)) { _, signposts in signposts }
    }

    /// The settings of `environment` as `/usr/bin/open` arguments (`--env NAME=value`, in name order), nothing when
    /// none is set.
    package static func openArguments(from environment: [String: String] = WindowScreenRequest.currentEnvironment()) -> [String] {
        variables(from: environment).sorted { $0.key < $1.key }.flatMap { ["--env", "\($0.key)=\($0.value)"] }
    }
}
