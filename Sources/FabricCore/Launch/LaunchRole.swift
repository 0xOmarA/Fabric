internal import Foundation
internal import os

/// The role the bundled `Fabric` executable runs, chosen once by `main.swift` before any other code
/// (backbone 1.4.1; G8, lint L15). Exactly two cases in every build and channel.
package enum LaunchRole: Sendable, Hashable {
    /// The app role: `AppRole.run()` (FabricAppRole). Selected only when no role argument is present.
    case app
    /// The headless agent role: `AgentRole.run()` (FabricAgentRole). Selected only by `agentArgument`.
    case agent
}

/// The canonical agent argument and the one role parser (backbone 1.4.1).
extension LaunchRole {
    /// The one argument that selects the agent role; the launchd plist passes exactly this element.
    package static let agentArgument = "--fabric-role=agent"

    /// Pure and unit-tested. Ignores `arguments[0]`. An element is role-like when, after removing every
    /// leading `-`, its ASCII-lowercased text starts with `fabric-role` or `role`, or equals `agent`.
    /// No role-like element: `.app`. Exactly one, byte-equal to `agentArgument`: `.agent`. Anything else
    /// (another value, another spelling, `--fabric-role agent` as two elements, `--role agent`, a
    /// repeated argument) throws; nothing role-like is ever read as the app role. Other elements (for
    /// example `-NSDocumentRevisionsDebugMode YES` added by Xcode) are ignored.
    package static func parse(_ arguments: [String]) throws(LaunchArgumentError) -> LaunchRole {
        let roleLike = arguments.enumerated().dropFirst().filter { isRoleLike($0.element) }
        guard let first = roleLike.first else {
            return .app
        }
        guard roleLike.count == 1 else {
            throw .repeatedRoleArgument(positions: roleLike.map(\.offset))
        }
        guard first.element.utf8.elementsEqual(agentArgument.utf8) else {
            throw .unrecognizedRoleArgument(position: first.offset)
        }
        return .agent
    }

    /// What `main.swift` calls: `parse`, and on a thrown error a `fault` log on `Log.launch` (the
    /// argument position, the text `.private`) followed by `exit(EX_USAGE)`, before any role code runs.
    package static func select(_ arguments: [String]) -> LaunchRole {
        do {
            return try parse(arguments)
        } catch {
            switch error {
            case .unrecognizedRoleArgument(let position):
                Log.launch.fault(
                    "refused role argument at position \(position, privacy: .public): \(arguments[position], privacy: .private)")
            case .repeatedRoleArgument(let positions):
                Log.launch.fault("refused repeated role arguments at positions \(positions, privacy: .public)")
            }
            exit(EX_USAGE)
        }
    }

    /// Whether an argument looks like a role argument.
    private static func isRoleLike(_ argument: String) -> Bool {
        let folded = argument.utf8.drop { $0 == UInt8(ascii: "-") }.map(asciiLowercased)
        return folded.starts(with: "fabric-role".utf8) || folded.starts(with: "role".utf8)
            || folded.elementsEqual("agent".utf8)
    }

    /// ASCII lower-casing of one byte; other bytes are unchanged (locale-independent, Law 24).
    private static func asciiLowercased(_ byte: UInt8) -> UInt8 {
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte + 32 : byte
    }
}

/// Why role selection refused the process arguments.
package enum LaunchArgumentError: Error, Sendable, Equatable {
    /// A role-like element that is not exactly `LaunchRole.agentArgument`.
    case unrecognizedRoleArgument(position: Int)
    /// More than one role-like element.
    case repeatedRoleArgument(positions: [Int])
}
