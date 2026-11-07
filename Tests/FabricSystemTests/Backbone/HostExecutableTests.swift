import Foundation
import Testing

/// How the system tests find `FabricHost` when no runner told them: a bare `swift test` or `swiftpm-testing-helper`
/// call exports no `FABRIC_HOST_BIN` (`scripts/test.sh` sets it for every suite, `report` to its release build's host).
@Suite
struct HostExecutableTests {
    /// Without `FABRIC_HOST_BIN`, the host is the executable SwiftPM built into the folder of this test bundle.
    @Test
    func hostWithoutEnvironmentIsTheExecutableBesideTheTestBundle() throws {
        // Arrange
        let environment: [String: String] = [:]

        // Act
        let host = try HostExecutable.url(environment: environment)
        let siblings = try FileManager.default.contentsOfDirectory(atPath: host.deletingLastPathComponent().path(percentEncoded: false))

        // Assert
        #expect(host.lastPathComponent == "FabricHost")
        #expect(FileManager.default.isExecutableFile(atPath: host.path(percentEncoded: false)))
        #expect(siblings.contains { $0.hasSuffix(".xctest") })
    }

    /// `FABRIC_HOST_BIN` wins over the bundle's folder, so a runner can point the tests at another build.
    @Test
    func environmentPathIsUsedAsGiven() throws {
        // Arrange
        let environment = ["FABRIC_HOST_BIN": "/opt/fabric/FabricHost"]

        // Act
        let host = try HostExecutable.url(environment: environment)

        // Assert
        #expect(host.path(percentEncoded: false) == "/opt/fabric/FabricHost")
    }
}
