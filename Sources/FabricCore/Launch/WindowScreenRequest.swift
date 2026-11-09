internal import Foundation

/// Which display a run asks its windows to open on: `FABRIC_WINDOW_SCREEN=builtin` asks for the Mac's built-in display
/// (FabricUI's `WindowScreenPlacement` moves the windows there). The machine's build and test queue sets it for every
/// job. A process started through LaunchServices (`open`, `NSWorkspace.openApplication`, XCUI) does not inherit the
/// caller's environment, so whatever starts a bundle that shows windows passes the request on with `forwarded(from:)`.
///
/// ```swift
/// configuration.environment = ["FABRIC_DATA_ROOT": root].merging(WindowScreenRequest.forwarded()) { _, forwarded in forwarded }
/// try Processes.tool("/usr/bin/open", ["-n"] + WindowScreenRequest.openArguments() + [app.path()])
/// ```
nonisolated package enum WindowScreenRequest {
    /// The environment variable.
    package static let variable = "FABRIC_WINDOW_SCREEN"
    /// Its value that asks for the built-in display.
    package static let builtin = "builtin"

    /// Whether `environment` asks for the built-in display (the value compared without regard to case).
    package static func asksForBuiltin(_ environment: [String: String]) -> Bool {
        environment[variable]?.lowercased() == builtin
    }

    /// The request of `environment` as variables for a child process: the variable and its value when it is set,
    /// nothing otherwise.
    package static func forwarded(from environment: [String: String] = currentEnvironment()) -> [String: String] {
        environment[variable].map { [variable: $0] } ?? [:]
    }

    /// The request of `environment` as `/usr/bin/open` arguments (`--env NAME=value`), nothing when it is unset.
    package static func openArguments(from environment: [String: String] = currentEnvironment()) -> [String] {
        forwarded(from: environment).flatMap { ["--env", "\($0.key)=\($0.value)"] }
    }

    /// This process's environment.
    package static func currentEnvironment() -> [String: String] {
        ProcessInfo.processInfo.environment
    }
}
