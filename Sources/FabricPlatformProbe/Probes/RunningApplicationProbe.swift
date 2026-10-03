internal import AppKit

/// W0-12 (backbone F24): what `NSRunningApplication(processIdentifier:)` reports for a pid, which decides how
/// Fabric's `RunningProcessProbe` confirms the headless role before `SIGTERM` (backbone 3.3).
@MainActor
enum RunningApplicationProbe {
    /// Resolves `pid` and reports whether it resolved and, if so, its bundle identifier, executable and
    /// activation policy.
    static func resolve(pid: Int32) -> [String: String] {
        guard let application = NSRunningApplication(processIdentifier: pid) else {
            return ["resolution": Resolution.unresolved.rawValue, "pid": String(pid)]
        }
        let values: [String: String?] = [
            "resolution": Resolution.resolved.rawValue,
            "pid": String(pid),
            "bundleIdentifier": application.bundleIdentifier,
            "executablePath": application.executableURL?.resolvingSymlinksInPath().path(),
            "policy": ActivationPolicyName.of(application.activationPolicy),
        ]
        return values.compactMapValues { $0 }
    }
}

/// Whether `NSRunningApplication` found the pid.
enum Resolution: String {
    /// It returned an application.
    case resolved
    /// It returned nothing.
    case unresolved
}
