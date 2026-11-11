internal import FabricCore
internal import FabricPlatform

/// What one launch of the probe does, decided from its arguments before any AppKit object exists.
///
/// The role half comes from `LaunchRole.select` (backbone 1.4.1), so the probe starts in the headless role only
/// for the exact `--fabric-role=agent` that launchd passes from the rendered plist; the probe half is the probe's
/// own `--platform-probe=<name>` option, which `LaunchRole.parse` ignores because it is not role-like.
enum ProbeInvocation: Equatable {
    /// The headless role stand-in: what launchd starts from the launch-agent plist.
    case headless
    /// The UI role stand-in: what LaunchServices starts (Finder, the Dock, `open`, a relayed activation).
    case interface(ActivationRequest)
    /// A probe that does one thing and exits, for checks that compare launch paths (EI K13).
    case oneShot(OneShotProbe)
    /// `--platform-probe=glass-shell`: the glass probe shell of DESIGN.md 4.2, which stays up until told to quit.
    case glassShell
}

/// Whether an interface-role launch carries a relayed activation (PN 1.8.7 `--activation <seq>`).
enum ActivationRequest: Equatable {
    /// An ordinary launch with no activation argument.
    case plainLaunch
    /// A launch by `openFreshInstance`, naming the activation it relays.
    case relayed(sequence: Int)
}

/// The one-shot probes, named by the value of `--platform-probe=`.
enum OneShotProbe: String, CaseIterable, Equatable {
    /// Read the custody item that the UI role created through LaunchServices.
    case keychainRead = "keychain-read"
    /// Add a separate item, to learn whether the launch path may write the login keychain.
    case keychainWrite = "keychain-write"
    /// Delete every item the probes created; run through LaunchServices so the deletion cannot prompt.
    case keychainCleanup = "keychain-cleanup"
    /// Ask macOS for the bundle's notification permission, which shows the system prompt: the owner's one-time setup
    /// command alone starts it (product owner 2026-11-09; Tests/Platform/ManualChecks.md), never a check or script.
    case requestNotifications = "request-notifications"
}

extension ProbeInvocation {
    /// The prefix of the probe's own option; the remainder names a `OneShotProbe`.
    static let probeOptionPrefix = "--platform-probe="

    /// The activation argument of a relayed launch, followed by its sequence as the next element: the option
    /// FabricPlatform's `ApplicationLauncher` writes, so both backends' launches parse alike.
    static let activationOption = ActivationArgument.option

    /// The probe name of the glass probe shell.
    static let glassShellName = "glass-shell"

    /// Combines the role chosen by `LaunchRole.select` with the probe's own arguments. Ignores `arguments[0]`.
    ///
    /// A probe option or an activation together with the agent role is refused, because launchd never passes
    /// either; more than one probe option, an unknown probe name, an activation without a positive sequence and
    /// an activation together with a one-shot probe are refused as well.
    static func parse(_ arguments: [String], role: LaunchRole) throws(ProbeArgumentError) -> ProbeInvocation {
        let options = arguments.dropFirst().filter { $0.hasPrefix(probeOptionPrefix) }
        let activation = try activationRequest(in: arguments)
        guard options.count <= 1 else {
            throw .repeatedProbeOption
        }
        switch role {
        case .agent:
            guard options.isEmpty, activation == .plainLaunch else {
                throw .conflictsWithAgentRole
            }
            return .headless
        case .app:
            guard let option = options.first else {
                return .interface(activation)
            }
            guard activation == .plainLaunch else {
                throw .activationWithOneShot
            }
            let name = String(option.dropFirst(probeOptionPrefix.count))
            if name == glassShellName {
                return .glassShell
            }
            guard let probe = OneShotProbe(rawValue: name) else {
                throw .unknownProbe
            }
            return .oneShot(probe)
        }
    }

    /// The activation request carried by `arguments`, or `.plainLaunch` when there is none.
    private static func activationRequest(in arguments: [String]) throws(ProbeArgumentError) -> ActivationRequest {
        let positions = arguments.indices.dropFirst().filter { arguments[$0] == activationOption }
        guard let position = positions.first else {
            return .plainLaunch
        }
        guard positions.count == 1 else {
            throw .repeatedActivation
        }
        let next = arguments.index(after: position)
        guard arguments.indices.contains(next), let sequence = Int(arguments[next]), sequence > 0 else {
            throw .missingActivationSequence
        }
        return .relayed(sequence: sequence)
    }
}

/// Why the probe refused its arguments; the process exits with `EX_USAGE` after a `fault` log.
enum ProbeArgumentError: Error, Equatable {
    /// More than one `--platform-probe=` element.
    case repeatedProbeOption
    /// A `--platform-probe=` value that names no `OneShotProbe`.
    case unknownProbe
    /// A probe option or an activation next to the agent role, which launchd never passes.
    case conflictsWithAgentRole
    /// More than one `--activation` element.
    case repeatedActivation
    /// `--activation` without a positive integer after it.
    case missingActivationSequence
    /// `--activation` next to a one-shot probe.
    case activationWithOneShot
}
