internal import AppKit
internal import Foundation

/// The facts a probe process records about itself: what launched it, under which identity, and how AppKit sees
/// it. PN-P1 reads `ppid` (1 for launchd), `policy` (`prohibited` for the headless role) and `bundleIdentifier`;
/// PN-P2 and PN-P5 read `buildID` to tell builds apart; every check reads `backend` to know which code performed the
/// platform calls it observed.
@MainActor
enum LaunchFacts {
    /// The record values describing the current process running `backend`, with the activation policy it holds
    /// right now. A value the process does not have (no bundle identifier outside a bundle) is left out, never
    /// replaced.
    static func current(backend: ProbeBackend) -> [String: String] {
        let bundle = Bundle.main
        let values: [String: String?] = [
            "ppid": String(getppid()),
            "bundleIdentifier": bundle.bundleIdentifier,
            "executablePath": bundle.executableURL?.resolvingSymlinksInPath().path(),
            "buildID": bundle.object(forInfoDictionaryKey: "FabricBuildID") as? String,
            "policy": ActivationPolicyName.of(NSApplication.shared.activationPolicy()),
            "arguments": CommandLine.arguments.dropFirst().joined(separator: " "),
            "backend": backend.rawValue,
        ]
        return values.compactMapValues { $0 }
    }
}

/// Stable names of `NSApplication.ActivationPolicy`, as records and the suite spell them.
enum ActivationPolicyName {
    /// The name of `policy`; a case added by a later macOS is named with its raw value.
    static func of(_ policy: NSApplication.ActivationPolicy) -> String {
        switch policy {
        case .regular: "regular"
        case .accessory: "accessory"
        case .prohibited: "prohibited"
        @unknown default: "unknown(\(policy.rawValue))"
        }
    }
}
