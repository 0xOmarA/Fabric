import FabricTestScratchTesting
import Foundation
import Testing

/// `swift build --target <TestTarget>` builds no executable, so a test that starts one from the build products would
/// fail in a folder that never built it, or pass on whatever binary an earlier build left there. Both runners use
/// the same product list. Check the single-target runner's actual build commands against the test sources.
@Suite(.scratchDirectory)
struct TestTargetProductsTests {
    /// The executables each test target's sources start: FabricHost wherever they use `HostExecutable` or
    /// `FABRIC_HOST_BIN`, and every product they find beside their own test bundle or another product
    /// (`Bundle(for:).bundleURL.deletingLastPathComponent()`, `HostExecutable.url().deletingLastPathComponent()` or a
    /// folder named `buildProducts`, followed by `.appending(path: "<Product>"`). The platform checks' folder is
    /// `Tests/Platform`, their target `FabricPlatformChecks`.
    static func started() throws -> [String: Set<String>] {
        let tests = Tooling.repositoryRoot.appending(path: "Tests", directoryHint: .isDirectory)
        let beside = /(?:bundleURL\.deletingLastPathComponent\(\)|\.url\(\)\.deletingLastPathComponent\(\)|buildProducts)\s*\.appending\(path: "([A-Za-z]+)"/
        var started: [String: Set<String>] = [:]
        let targets = try FileManager.default.contentsOfDirectory(atPath: tests.path(percentEncoded: false))
            .filter { ($0.hasPrefix("Fabric") && $0.hasSuffix("Tests") && $0 != "FabricToolingTests") || $0 == "Platform" }
        for name in targets {
            let target = name == "Platform" ? "FabricPlatformChecks" : name
            let folder = tests.appending(path: name, directoryHint: .isDirectory)
            let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
            for file in files {
                let text = try String(contentsOf: file, encoding: .utf8)
                var programs = Set(text.matches(of: beside).map { String($0.output.1) })
                if text.contains("HostExecutable") || text.contains("FABRIC_HOST_BIN") {
                    programs.insert("FabricHost")
                }
                started[target, default: []].formUnion(programs)
            }
        }
        return started.filter { !$0.value.isEmpty }
    }

    @Test func everyStartedExecutableIsBuiltWithItsTarget() async throws {
        // Arrange
        let started = try Self.started()
        let repository = try await RunnerStandIns.make()

        // Act
        let result = try await Tooling.run(
            Tooling.script("test-target.sh"), arguments: started.keys.sorted() + ["--build-only"],
            environment: repository.environment)
        let builds = try repository.lines(of: repository.swiftLog)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(started["FabricMCPRelayTests"]?.contains("FabricMCPBridge") == true)
        #expect(started["FabricCapabilityTests"]?.contains("FabricHost") == true)
        #expect(started["FabricSystemTests"]?.contains("Fabric") == true)
        #expect(started["FabricPlatformChecks"]?.contains("Fabric") == true)
        for (target, programs) in started {
            let index = try #require(builds.firstIndex(of: "build --target \(target)"))
            let products = builds.dropFirst(index + 1).prefix { $0.hasPrefix("build --product ") }
            for program in programs {
                #expect(products.contains("build --product \(program)"), "\(target) needs \(program), got \(products)")
            }
        }
    }
}
