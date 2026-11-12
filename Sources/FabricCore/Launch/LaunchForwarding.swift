internal import Foundation

/// The run settings a process passes on to a process LaunchServices or launchd starts, which inherits none of its
/// environment: the window-screen request (`WindowScreenRequest`) and the signpost switch (`SignpostSwitch`), each
/// only when it is set. A process started with `Process` inherits the whole environment and needs none of this.
///
/// A process launchd starts from a job it was not handed (an agent `SMAppService` registered from a signed bundle)
/// gets no variable at all: for those the run leaves each setting in a file of its own (`storedFiles`, written from
/// `storedSettings(of:)`) where the process finds it from its bundle location, and the process takes them on with
/// `adopting(_:into:)` before it reads them (the platform suite's results folder and probe).
///
/// ```swift
/// configuration.environment = LaunchForwarding.variables()
/// try Processes.tool("/usr/bin/open", ["-n"] + LaunchForwarding.openArguments() + [app.path()])
/// let environment = LaunchForwarding.adopting { name in try? String(contentsOf: folder.appending(path: name), encoding: .utf8) }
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

    /// Each forwarded setting's variable and the name of the file a run leaves it in for a process launchd starts.
    package static let storedFiles: [(variable: String, fileName: String)] = [
        (WindowScreenRequest.variable, WindowScreenRequest.fileName), (SignpostSwitch.variable, SignpostSwitch.fileName),
    ]

    /// The files a run leaves for the settings of `environment`: each set setting's file name and its value.
    package static func storedSettings(of environment: [String: String] = WindowScreenRequest.currentEnvironment()) -> [String: String] {
        let set = variables(from: environment)
        return Dictionary(uniqueKeysWithValues: storedFiles.compactMap { stored in set[stored.variable].map { (stored.fileName, $0) } })
    }

    /// `environment` with every setting it lacks taken on from its file, whose text `read` gives for a file name
    /// (nil when there is none): the trimmed text when it is not empty. A setting the process was started with wins.
    package static func adopting(
        _ read: (String) -> String?, into environment: [String: String] = WindowScreenRequest.currentEnvironment()
    ) -> [String: String] {
        var adopted = environment
        for stored in storedFiles where environment[stored.variable] == nil {
            if let value = read(stored.fileName)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                adopted[stored.variable] = value
            }
        }
        return adopted
    }
}
