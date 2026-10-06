package import FabricRuntime

/// The activation argument of a UI-role launch by `ActivationRelay` (PN 1.8.7 step 2): `--activation <seq>` names
/// the `activation_request` row the launched process opens, and no argument means its last state.
///
/// The launcher writes it and the UI role reads it with the same definition, so the two cannot disagree. It is
/// never role-like (backbone 1.4.1): `LaunchRole.select` ignores it, and a LaunchServices launch can never start the
/// headless role.
///
/// ```swift
/// configuration.arguments = ActivationArgument.arguments(for: .request(seq))     // ["--activation", "7"]
/// let launch = try ActivationArgument.parse(CommandLine.arguments)               // .request(seq)
/// ```
package enum ActivationArgument {
    /// The option that precedes the sequence number.
    package static let option = "--activation"

    /// The launch arguments that name `activation`.
    package static func arguments(for activation: ActivationLaunch) -> [String] {
        switch activation {
        case .request(let sequence): [option, String(sequence.value)]
        case .lastState: []
        }
    }

    /// The activation `arguments` (a process's full argument list, the executable first) name: a request when the
    /// option is followed by a positive sequence number, the last state when the option is absent.
    package static func parse(_ arguments: [String]) throws(ActivationArgumentError) -> ActivationLaunch {
        let positions = arguments.indices.dropFirst().filter { arguments[$0] == option }
        guard let position = positions.first else {
            return .lastState
        }
        guard positions.count == 1 else {
            throw .repeated
        }
        let valueIndex = arguments.index(after: position)
        guard valueIndex < arguments.endIndex, let value = Int64(arguments[valueIndex]), value > 0 else {
            throw .missingSequence
        }
        return .request(ActivationSequence(value: value))
    }
}

/// Why the activation argument did not parse.
package enum ActivationArgumentError: Error, Sendable, Equatable {
    /// The option appears more than once.
    case repeated
    /// The option is not followed by a positive sequence number.
    case missingSequence
}
