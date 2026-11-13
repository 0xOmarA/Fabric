import Foundation
import Testing

/// `swift build --target <TestTarget>` builds no executable, so a test that starts one from the build products would
/// fail in a folder that never built it, or pass on whatever binary an earlier build left there. Both runners build
/// those executables with their target from a table named `RUNTIME_EXECUTABLES` (`scripts/test.sh`'s planned build and
/// `scripts/test-target.sh`); this keeps both tables complete.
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

    /// The `RUNTIME_EXECUTABLES` table of `script`, by target.
    static func table(of script: String) throws -> [String: Set<String>] {
        let text = try String(contentsOf: Tooling.script(script), encoding: .utf8)
        let table = try #require(text.firstMatch(of: #/\nRUNTIME_EXECUTABLES=\(([^)]*)\)/#)?.output.1, "\(script) has no RUNTIME_EXECUTABLES")
        return Dictionary(uniqueKeysWithValues: table.matches(of: #/\x{22}([A-Za-z]+):([A-Za-z ]+)\x{22}/#).map {
            (String($0.output.1), Set($0.output.2.split(separator: " ").map(String.init)))
        })
    }

    /// Each executable a target's tests start is in both runners' tables for that target, the bridge of the relay
    /// tests, FabricHost of the capability tests, the app the system tests start beside the host and the app the
    /// platform checks start among them (their role dispatch checks run without the platform suite's opt-in, so a run
    /// of that target alone starts whatever app the build folder holds).
    @Test(arguments: ["test.sh", "test-target.sh"])
    func everyStartedExecutableIsBuiltWithItsTarget(script: String) throws {
        // Arrange
        let started = try Self.started()

        // Act
        let listed = try Self.table(of: script)
        let missing = started.flatMap { target, programs in programs.subtracting(listed[target] ?? []).map { "\(target):\($0)" } }

        // Assert
        #expect(started["FabricMCPRelayTests"]?.contains("FabricMCPBridge") == true)
        #expect(started["FabricCapabilityTests"]?.contains("FabricHost") == true)
        #expect(started["FabricSystemTests"]?.contains("Fabric") == true)
        #expect(started["FabricPlatformChecks"]?.contains("Fabric") == true)
        #expect(missing.sorted() == [], "\(script) does not build \(missing.sorted())")
    }

    /// The two runners' tables are the same, so a target's programs never differ between a suite run and a run of
    /// that target alone.
    @Test func bothRunnersShareOneTable() throws {
        // Arrange
        let suite = try Self.table(of: "test.sh")

        // Act
        let target = try Self.table(of: "test-target.sh")

        // Assert
        #expect(suite == target)
    }
}
