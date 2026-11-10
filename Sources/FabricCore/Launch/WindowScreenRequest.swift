internal import Foundation

/// Which display a run asks its windows to open on: `FABRIC_WINDOW_SCREEN=builtin` asks for the Mac's built-in display
/// (FabricUI's `WindowScreenPlacement` moves the windows there). The machine's build and test queue sets it for every
/// job. A process started through LaunchServices (`open`, `NSWorkspace.openApplication`, XCUI) does not inherit the
/// caller's environment, so whatever starts a bundle that shows windows passes the request on with `forwarded(from:)`.
/// A process launchd starts (an agent registered through `SMAppService`) gets no environment from the run at all; for
/// those the run leaves the request in a file the process finds from its bundle location (`fileName`, the platform
/// suite's results folder), and the process adds it to the environment it forwards (`adoption(of:in:)`).
///
/// ```swift
/// configuration.environment = ["FABRIC_DATA_ROOT": root].merging(WindowScreenRequest.forwarded()) { _, forwarded in forwarded }
/// try Processes.tool("/usr/bin/open", ["-g", "-n"] + WindowScreenRequest.openArguments() + [app.path()])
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

    /// Whether a window the run cannot place before it shows must not be opened: `environment` asks for the built-in
    /// display and `displays` (one entry per attached display, true for the Mac's built-in one) has a display that is not
    /// the built-in one, beside it or alone (the lid closed). Another app opens its windows where it chooses (System
    /// Settings' panes, Control Center, notification banners), the main display, and nothing of the run can move them
    /// before they show, so a run skips whatever would open one then: the platform suite's checks that drive System
    /// Settings or Control Center, post notifications or may raise a Keychain dialog. With the built-in display alone, no
    /// display or no request, nothing is ruled out here; what would take the person's focus (the driver's System
    /// Settings and Control Center sessions, AA-P7's terminal windows) is ruled out whenever the run asks
    /// (`allowsActivation`).
    package static func forbidsUnplacedWindows(_ environment: [String: String], displays: [Bool]) -> Bool {
        asksForBuiltin(environment) && displays.contains(false)
    }

    /// Whether a process of the run may activate itself or an app it opens: never while `environment` asks for the
    /// built-in display, whatever displays are attached, because activating takes the person's keyboard focus and puts
    /// the app's menus in the menu bar, which no placement can keep off the display they are using. A check whose
    /// subject is activation is skipped then instead (the platform suite's `.takesFocus`).
    package static func allowsActivation(_ environment: [String: String]) -> Bool {
        !asksForBuiltin(environment)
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

    /// The file a run leaves its request in for processes launchd starts, holding the variable's value.
    package static let fileName = "window-screen-request"

    /// The value a process takes on from `stored`, the text of the request file (nil when there is none): the trimmed
    /// text when it is not empty and `environment` has no request of its own, nil otherwise (a request the process
    /// was started with wins).
    package static func adoption(of stored: String?, in environment: [String: String] = currentEnvironment()) -> String? {
        guard environment[variable] == nil, let value = stored?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    /// `environment` with the value taken on from `stored` (`adoption(of:in:)`), unchanged when there is none.
    package static func adopting(_ stored: String?, into environment: [String: String] = currentEnvironment()) -> [String: String] {
        guard let value = adoption(of: stored, in: environment) else {
            return environment
        }
        return environment.merging([variable: value]) { _, adopted in adopted }
    }

    /// This process's environment.
    package static func currentEnvironment() -> [String: String] {
        ProcessInfo.processInfo.environment
    }
}
