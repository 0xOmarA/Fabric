import FabricCore
import FabricTestScratchTesting
import Foundation
import Testing

/// BB-A32: the launch-agent plist and the one role parser can never disagree (backbone 1.4.1; attacks
/// R3-INTEGRITY-05, R3-NOTIFICATIONS-02). The parser's own table is in FabricCoreTests; this suite holds the plist
/// half, which reads the checked-in template and the plists `scripts/bundle.sh` renders, and the process half, which
/// starts the built `Fabric` executable.
@Suite(.scratchDirectory) struct RoleDispatchTests {
    /// `ProgramArguments` of the checked-in template and of every plist `bundle.sh` renders (both channels and
    /// the platform suite's scratch identifier) select the agent role.
    @Test func roleDispatchSelectsOnlyByTheCanonicalArgument() throws {
        // Arrange
        let rendered = try [["--channel", "development"], ["--channel", "release"], ["--suite", "platform"]].map(Self.render)
        let plists = [Repository.agentTemplate] + rendered

        // Act
        let roles = try plists.map { try LaunchRole.parse(try Repository.programArguments(of: $0)) }

        // Assert
        #expect(roles == [.agent, .agent, .agent, .agent])
        #expect(try Repository.programArguments(of: Repository.agentTemplate) == ["Contents/MacOS/Fabric", "--fabric-role=agent"])
    }

    /// Every near miss of the plist's agent argument is refused by the parser with the position it was found at,
    /// and none falls back to the app role, which would start a UI from launchd.
    @Test func malformedVariantsOfThePlistArgumentAreRefusedAndNoneSelectsTheApp() throws {
        // Arrange
        let variants = try Self.malformedVariants()

        // Act
        let errors = variants.map(Self.failure)

        // Assert
        let expected: [LaunchArgumentError?] = [
            .repeatedRoleArgument(positions: [1, 2]), .repeatedRoleArgument(positions: [1, 2]),
            .unrecognizedRoleArgument(position: 1), .unrecognizedRoleArgument(position: 1),
            .unrecognizedRoleArgument(position: 1), .repeatedRoleArgument(positions: [1, 2]),
        ]
        #expect(errors == expected)
    }

    /// The built `Fabric` executable, started with each malformed variant, exits with `EX_USAGE` from
    /// `LaunchRole.select` before any role code runs (BB-A32, BB-A28's refusal half).
    @Test func builtExecutableExitsWithUsageStatusOnEveryMalformedRoleArgument() throws {
        // Arrange
        let executable = Repository.buildProducts.appending(path: "Fabric")
        let variants = try Self.malformedVariants()

        // Act
        let statuses = try variants.map { try Processes.run(executable, arguments: Array($0.dropFirst())).status }

        // Assert
        #expect(statuses == Array(repeating: EX_USAGE, count: variants.count))
    }

    /// The template's array with its agent argument replaced by each malformed spelling of backbone 1.4.1.
    private static func malformedVariants() throws -> [[String]] {
        let canonical = try Repository.programArguments(of: Repository.agentTemplate)
        let path = try #require(canonical.first)
        return [
            [path, "--role", "agent"], [path, "--fabric-role", "agent"], [path, "--fabric-role=Agent"],
            [path, "--fabric-role=app"], [path, "agent"], canonical + [LaunchRole.agentArgument],
        ]
    }

    /// The launch-agent plist `bundle.sh agent-plist` renders with these options, in a scratch folder.
    private static func render(_ options: [String]) throws -> URL {
        let output = try Repository.scratchFolder(named: "agent-plist").appending(path: "agent.plist")
        let outcome = try Processes.script("bundle.sh", ["agent-plist", "--output", output.path()] + options)
        guard outcome.status == 0 else {
            throw PlatformCheckError.processFailed("bundle.sh agent-plist \(options): \(outcome.standardError)")
        }
        return output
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
