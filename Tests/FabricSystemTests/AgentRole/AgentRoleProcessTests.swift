import FabricCore
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The built `Fabric` executable in its agent role outside an assembled bundle (PN 1.2.4; backbone 1.4.1): the
/// dispatcher selects the agent role, and the role, finding no `FabricBuildID`, logs a fault and exits with `EX_CONFIG`
/// before it opens or creates any data root, so a bare `swift run` of the agent can never touch the owner's channel root.
@Suite(.scratchDirectory)
struct AgentRoleProcessTests {
    /// The bare executable started with the agent argument exits with `EX_CONFIG`, shows no window, and leaves the home
    /// folder it was given (`CFFIXED_USER_HOME`, where Foundation finds Application Support) empty.
    @Test func agentRoleOutsideAnAssembledBundleExitsBeforeTouchingAnyDataRoot() throws {
        // Arrange
        let home = try TestScratch.newFolder(named: "home")
        let executable = try BuiltFabric.url()

        // Act
        let process = Process()
        process.executableURL = executable
        process.arguments = [LaunchRole.agentArgument]
        process.environment = ProcessInfo.processInfo.environment.merging(["CFFIXED_USER_HOME": home.path(percentEncoded: false)]) { _, new in new }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let created = try FileManager.default.contentsOfDirectory(atPath: home.path(percentEncoded: false))

        // Assert
        #expect(process.terminationReason == .exit)
        #expect(process.terminationStatus == EX_CONFIG)
        #expect(created.isEmpty)
    }
}

/// Where the built `Fabric` executable is: beside `FabricHost` (`FABRIC_HOST_BIN`, set by `scripts/test.sh`), else in the
/// build products folder that holds this test bundle.
enum BuiltFabric {
    /// The executable's URL.
    static func url() throws -> URL {
        let candidate = try HostExecutable.url().deletingLastPathComponent().appending(path: "Fabric", directoryHint: .notDirectory)
        guard FileManager.default.isExecutableFile(atPath: candidate.path(percentEncoded: false)) else {
            throw HarnessFailure.toolMissing(name: "Fabric", path: candidate.path(percentEncoded: false))
        }
        return candidate
    }
}
