import FabricAgentAccess
import FabricCore
@testable import FabricHostKit
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `--seeded-fault <name>` (agent access 17.5): each name is one fixture's fault, which needs the fixture catalog, so a
/// test cannot seed a fault the host never serves; a fixture's fault serves its variant in the fixture's place and
/// nothing else.
@Suite(.scratchDirectory)
struct HostSeededFaultOptionTests {
    /// The seeded fault of an agent host with `extra`, or why the host refuses it.
    private static func seeded(_ extra: [String], role: String = "agent") throws -> Result<SeededFault?, HostOptionError> {
        let root = try TestScratch.newFolder(named: "seeded").path(percentEncoded: false)
        do {
            return .success(try HostOptions.parse(["--host-role", role, "--root", root] + extra).seededFault)
        } catch {
            return .failure(error)
        }
    }

    /// Each name is its fault on a host serving the fixtures, on either role; no option is no fault. An unknown name, a
    /// fault on production's catalog and a fault without agent access are refused.
    @Test func seededFaultsNeedTheFixtureCatalog() throws {
        // Arrange
        let fixtures = ["--agent-access", "fixtures", "--access-port", "any"]
        let production = ["--agent-access", "on", "--access-port", "any"]

        // Act
        let named = try SeededFault.allCases.map { fault throws in try Self.seeded(fixtures + ["--seeded-fault", fault.rawValue]) }
        let onApp = try Self.seeded(fixtures + ["--seeded-fault", "wrong-annotation"], role: "app")
        let none = try Self.seeded(fixtures)
        let unknown = try Self.seeded(fixtures + ["--seeded-fault", "no-such-fault"])
        let onProduction = try Self.seeded(production + ["--seeded-fault", "wrong-annotation"])
        let withoutAccess = try Self.seeded(["--seeded-fault", "wrong-annotation"])

        // Assert
        #expect(named == SeededFault.allCases.map { .success($0) })
        #expect(onApp == .success(.wrongAnnotation))
        #expect(none == .success(nil))
        #expect(unknown == .failure(.malformed("--seeded-fault", "no-such-fault")))
        #expect(onProduction == .failure(.malformed("--seeded-fault", "wrong-annotation needs --agent-access fixtures")))
        #expect(withoutAccess == .failure(.malformed("--seeded-fault", "needs --agent-access fixtures")))
    }

    /// A fixture's fault serves the same tools in the same order, each the catalog's checks admit: the schema mismatch
    /// lists `fixture_device_preference` exactly as the fixture does (only its answers break the schema), the wrong
    /// annotation changes `fixture_step`'s declared effect alone, the untrusted text changes no listing; no fault serves
    /// the catalog as it is.
    @Test func fixtureFaultsReplaceOnlyTheirFixture() throws {
        // Arrange
        let plain = try AccessCatalog(entries: HostAccessCatalog.withFixtures.entries).descriptors
        let annotated: [SeededFault: String] = [.wrongAnnotation: "fixture_step"]

        // Act
        var changed: [SeededFault: [String]] = [:]
        var reannotated: [SeededFault: [String]] = [:]
        var names: [SeededFault: [ToolName]] = [:]
        for fault in SeededFault.allCases {
            let served = try AccessCatalog(entries: SeededFault.entries(of: .withFixtures, seeding: fault)).descriptors
            names[fault] = served.map(\.name)
            changed[fault] = zip(plain, served).filter { $0.0.inputSchema != $0.1.inputSchema || $0.0.outputSchema != $0.1.outputSchema }
                .map(\.0.name.rawValue)
            reannotated[fault] = zip(plain, served).filter { $0.0.effect != $0.1.effect }.map(\.0.name.rawValue)
        }
        let unseeded = try AccessCatalog(entries: SeededFault.entries(of: .withFixtures, seeding: nil)).descriptors.map(\.name)

        // Assert
        for fault in SeededFault.allCases {
            #expect(names[fault] == plain.map(\.name))
            #expect(changed[fault] == [], "\(fault)")
            #expect(reannotated[fault] == annotated[fault].map { [$0] } ?? [], "\(fault)")
        }
        #expect(unseeded == plain.map(\.name))
    }
}
