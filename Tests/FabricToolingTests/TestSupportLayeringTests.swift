import FabricTestScratchTesting
import Testing

/// CR-W13-18: the time, store and server support targets sit low enough in the graph that unit-test targets can link
/// them, every test target links the manual clocks, and FabricTestDoubles builds on all three. Checked on the graph
/// SwiftPM evaluates from the checked-in manifest.
@Suite(.scratchDirectory)
struct TestSupportLayeringTests {
    /// The support a unit-test target links when its library's closure holds the key (BB 1.5).
    private static let supportByReach: [String: String] = ["FabricStore": "FabricTestStore", "FabricAPI": "FabricTestServer"]

    /// The direct dependencies BB 1.1 gives each new support target, the implicit FabricCore and FabricJSON included.
    private static let supportDependencies: [String: Set<String>] = [
        "FabricTestTime": ["FabricCore", "FabricJSON"],
        "FabricTestStore": ["FabricStore", "FabricSQLite", "FabricTestScratch", "FabricTestTime", "FabricCore", "FabricJSON"],
        "FabricTestServer": ["FabricAPI", "FabricCrypto", "FabricProtocol", "FabricTestTime", "FabricCore", "FabricJSON"],
    ]

    /// Every test target, unit and suite alike, can import FabricTestTime, so no test is left without an injected
    /// clock to drive.
    @Test func everyTestTargetLinksTheManualClockSupport() async throws {
        // Arrange
        let manifest = try await EvaluatedManifest.checkedIn()

        // Act
        let without = manifest.testTargets.filter { !(manifest.dependencies[$0] ?? []).contains("FabricTestTime") }

        // Assert
        #expect(manifest.testTargets.contains("FabricToolingTests"))
        #expect(manifest.testTargets.contains("FabricIntegrationTests"))
        #expect(without.sorted() == [])
    }

    /// A library's unit-test target links FabricTestStore exactly when the library reaches FabricStore and
    /// FabricTestServer exactly when it reaches FabricAPI; FabricSyncTests and FabricRuntimeTests get both.
    @Test func unitTestTargetsLinkStoreAndServerSupportExactlyWhenTheirLibraryReachesThem() async throws {
        // Arrange
        let manifest = try await EvaluatedManifest.checkedIn()
        let libraries = manifest.regularTargets.filter { !$0.hasPrefix("FabricTest") && manifest.testTargets.contains("\($0)Tests") }

        // Act
        let mismatches = libraries.flatMap { library in
            let reach = manifest.closure(of: library)
            let links = Set(manifest.dependencies["\(library)Tests"] ?? [])
            return Self.supportByReach.compactMap { reached, support in
                reach.contains(reached) == links.contains(support) ? nil : "\(library)Tests/\(support)"
            }
        }

        // Assert
        #expect(libraries.contains("FabricSQLite"))
        #expect(libraries.contains("FabricRuntime"))
        #expect(mismatches.sorted() == [])
        #expect(Set(manifest.dependencies["FabricSyncTests"] ?? []).isSuperset(of: ["FabricTestTime", "FabricTestStore"]))
        #expect(Set(manifest.dependencies["FabricRuntimeTests"] ?? []).isSuperset(of: ["FabricTestTime", "FabricTestStore"]))
        #expect(!(manifest.dependencies["FabricSQLiteTests"] ?? []).contains("FabricTestStore"))
    }

    /// The support targets depend on exactly the libraries BB 1.1 names, and FabricTestDoubles sits on all three so
    /// its doubles can build on them.
    @Test func supportTargetsDependOnTheirLibrariesAndTestDoublesOnTheSupport() async throws {
        // Arrange
        let manifest = try await EvaluatedManifest.checkedIn()

        // Act
        let dependencies = Self.supportDependencies.keys.reduce(into: [String: Set<String>]()) { found, support in
            found[support] = Set(manifest.dependencies[support] ?? [])
        }
        let doubles = Set(manifest.dependencies["FabricTestDoubles"] ?? [])

        // Assert
        #expect(dependencies == Self.supportDependencies)
        #expect(doubles.isSuperset(of: Self.supportDependencies.keys))
    }
}
