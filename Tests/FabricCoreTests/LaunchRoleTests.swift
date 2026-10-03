import FabricCore
import Testing

/// The one role parser of the bundled executable (backbone 1.4.1; attacks R3-INTEGRITY-05,
/// R3-NOTIFICATIONS-02). The plist half of BB-A32 is W0.7's.
struct LaunchRoleTests {
    /// The executable path at `argv[0]`.
    private static let path = "/Applications/Fabric.app/Contents/MacOS/Fabric"

    /// A launch without the role argument is the app, whatever other arguments AppKit or a debugger passes
    /// (backbone 1.4.1).
    @Test func absentRoleArgumentSelectsTheAppAndOtherArgumentsAreIgnored() throws {
        // Arrange
        let launches = [[Self.path], [Self.path, "-NSDocumentRevisionsDebugMode", "YES"], [Self.path, "--self-test", "case"], []]

        // Act
        let roles = try launches.map { try LaunchRole.parse($0) }

        // Assert
        #expect(roles == [.app, .app, .app, .app])
    }

    /// Only the exact `--fabric-role=agent` argument of the launch-agent plist selects the agent role,
    /// wherever it appears after `argv[0]` (backbone 1.4.1).
    @Test func exactAgentArgumentSelectsTheAgent() throws {
        // Arrange
        let arguments = [Self.path, "-NSDocumentRevisionsDebugMode", "YES", "--fabric-role=agent"]

        // Act
        let role = try LaunchRole.parse(arguments)

        // Assert
        #expect(role == .agent)
        #expect(LaunchRole.agentArgument == "--fabric-role=agent")
    }

    /// A near miss of the role argument must never fall back to the app, which would start a second UI from
    /// launchd (attacks R3-INTEGRITY-05, R3-NOTIFICATIONS-02): each variant throws with the position it was
    /// found at.
    @Test func everyMalformedRoleArgumentThrowsAndNoneSelectsTheApp() {
        // Arrange
        let malformed: [[String]] = [
            [Self.path, "--role", "agent"], [Self.path, "--fabric-role", "agent"], [Self.path, "--fabric-role=Agent"],
            [Self.path, "--fabric-role=app"], [Self.path, "agent"], [Self.path, "--fabric-role=agent", "--fabric-role=agent"],
            [Self.path, "-ROLE=agent"], [Self.path, "--fabric-role=agent "],
        ]

        // Act
        let errors = malformed.map(Self.failure)

        // Assert
        let expected: [LaunchArgumentError?] = [
                .repeatedRoleArgument(positions: [1, 2]), .repeatedRoleArgument(positions: [1, 2]),
                .unrecognizedRoleArgument(position: 1), .unrecognizedRoleArgument(position: 1),
                .unrecognizedRoleArgument(position: 1), .repeatedRoleArgument(positions: [1, 2]),
                .unrecognizedRoleArgument(position: 1), .unrecognizedRoleArgument(position: 1),
            ]
        #expect(errors == expected)
    }

    /// `argv[0]` is the executable path and is never parsed as a role argument, even when it happens to spell
    /// one.
    @Test func argumentZeroIsNeverReadAsARole() throws {
        // Arrange
        let arguments = ["--fabric-role=agent"]

        // Act
        let role = try LaunchRole.parse(arguments)

        // Assert
        #expect(role == .app)
    }

    /// The error `parse` throws for `arguments`, or `nil` when it selects a role.
    private static func failure(_ arguments: [String]) -> LaunchArgumentError? {
        do {
            _ = try LaunchRole.parse(arguments)
            return nil
        } catch {
            return error
        }
    }
}
