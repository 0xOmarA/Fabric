/// What the suite asks a running probe role to do, over the command channel; the role's `ProbeOperations` perform
/// the platform calls.
enum ProbeCommand: Equatable {
    /// Record the launch facts again; also proves that a distributed notification reached the process (PN-P4).
    case ping
    /// Post a notification with this identifier (PN-P5, PN-P6, PN-M1, PN-M2).
    case post(identifier: String)
    /// Record the identifiers of every delivered notification of the bundle (PN-P6, W0-6).
    case listDelivered
    /// Remove the delivered notification with this identifier (PN-P6).
    case remove(identifier: String)
    /// Remove every delivered notification of the bundle, so a check never finds one an earlier run left.
    case removeAllDelivered
    /// Record the notification authorization status (PN-P5).
    case authorization
    /// Request notification authorization, which may show the system prompt: sent by the suite only while
    /// `FabricTestDriver` waits to answer it (authorising an undecided scratch identifier, PN-M8).
    case requestAuthorization
    /// Run one Keychain operation on the custody item (PN-P5, EI K12, K13).
    case keychain(KeychainOperation)
    /// Register the agent job from this process (PN-P1, PN-P2).
    case register
    /// Unregister the agent job from this process; from the headless role this is W0-9.
    case unregister
    /// Record the agent job's status.
    case registrationStatus
    /// Record what the backend learns about this pid: `NSRunningApplication(processIdentifier:)` (W0-12, BB F24) or
    /// `RunningProcessProbe`'s classification.
    case resolveApplication(pid: Int32)
    /// Read the Electron fuses of the framework binary at this path with `ElectronFuses`, as the measurement does for an
    /// Electron application (AA 3.5 step 6, AA-P7): the installed desktop client's fuses, read with no session of it.
    case readElectronFuses(path: String)
    /// Launch a fresh UI-role instance of this bundle with `--activation <sequence>` (PN 1.8.7, PN-P3).
    case openFreshInstance(sequence: Int)
    /// Post the process signal the headless role records when it arrives (PN-P4).
    case postSignal
    /// Record the result and terminate the process.
    case quit
}

/// The Keychain operations a probe performs on its items (service `<bundle id>.probe`).
enum KeychainOperation: String, Equatable, CaseIterable {
    /// Replace the custody item with fresh random bytes (`SecItemDelete`, then `SecItemAdd`).
    case create
    /// Query the custody item with its data requested (`SecItemCopyMatching`).
    case read
    /// Write fresh random bytes into the custody item (`SecItemUpdate`), as `CustodyMirror` does (EI K12).
    case update
    /// Delete every probe item (`SecItemDelete`).
    case delete
}

/// One decoded command with its addressing.
struct ProbeRequest: Equatable {
    /// Echoed in the result record so the suite can match answers to questions.
    let token: String
    /// The role that should perform the command; processes of other roles ignore it.
    let target: ProbeRole
    /// What to do.
    let command: ProbeCommand
}

extension ProbeRequest {
    /// Decodes the `userInfo` of a command notification: `token`, `target` (a `ProbeRole` raw value),
    /// `command` (the case name) and, for commands that carry one, `argument`.
    static func decode(_ userInfo: [String: String]) throws(ProbeCommandError) -> ProbeRequest {
        guard let token = userInfo["token"] else {
            throw .missingField("token")
        }
        guard let targetName = userInfo["target"], let target = ProbeRole(rawValue: targetName) else {
            throw .missingField("target")
        }
        guard let name = userInfo["command"] else {
            throw .missingField("command")
        }
        return ProbeRequest(token: token, target: target, command: try command(named: name, argument: userInfo["argument"]))
    }

    /// The command called `name`, with its argument decoded where it needs one.
    private static func command(named name: String, argument: String?) throws(ProbeCommandError) -> ProbeCommand {
        switch name {
        case "ping": return .ping
        case "listDelivered": return .listDelivered
        case "authorization": return .authorization
        case "requestAuthorization": return .requestAuthorization
        case "register": return .register
        case "unregister": return .unregister
        case "registrationStatus": return .registrationStatus
        case "quit": return .quit
        case "post": return .post(identifier: try text(argument))
        case "remove": return .remove(identifier: try text(argument))
        case "removeAllDelivered": return .removeAllDelivered
        case "postSignal": return .postSignal
        case "keychain":
            guard let operation = KeychainOperation(rawValue: try text(argument)) else {
                throw .badArgument(name)
            }
            return .keychain(operation)
        case "resolveApplication":
            guard let pid = Int32(try text(argument)), pid > 0 else {
                throw .badArgument(name)
            }
            return .resolveApplication(pid: pid)
        case "readElectronFuses": return .readElectronFuses(path: try text(argument))
        case "openFreshInstance":
            guard let sequence = Int(try text(argument)), sequence > 0 else {
                throw .badArgument(name)
            }
            return .openFreshInstance(sequence: sequence)
        default:
            throw .unknownCommand(name)
        }
    }

    /// A present, non-empty argument.
    private static func text(_ argument: String?) throws(ProbeCommandError) -> String {
        guard let argument, !argument.isEmpty else {
            throw .missingField("argument")
        }
        return argument
    }
}

/// Why a command notification could not be decoded; the probe records it as `commandRefused`.
enum ProbeCommandError: Error, Equatable {
    /// A required `userInfo` field is missing or not one of its allowed values.
    case missingField(String)
    /// The command name is not one of `ProbeCommand`'s.
    case unknownCommand(String)
    /// The argument of this command does not decode.
    case badArgument(String)
}
