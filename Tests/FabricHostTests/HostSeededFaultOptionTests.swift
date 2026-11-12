import FabricAgentAccess
import FabricCore
@testable import FabricHostKit
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `--seeded-fault <name>` (agent access 17.5): each name is one fault, a fixture's fault needs the fixture catalog, an
/// agent-access host's fault needs agent access on and an app host's fault the app role, so a test cannot seed a fault
/// the host never serves; a fixture's fault serves its variant in the fixture's place and nothing else, and
/// `missing-audit-row` drops exactly the rows of calls that succeeded from `agent.sqlite`.
@Suite(.scratchDirectory)
struct HostSeededFaultOptionTests {
    /// The seeded fault of a host of `role` (the agent's by default) with `extra`, or why the host refuses it.
    private static func seeded(_ extra: [String], role: String = "agent") throws -> Result<SeededFault?, HostOptionError> {
        let root = try TestScratch.newFolder(named: "seeded").path(percentEncoded: false)
        do {
            return .success(try HostOptions.parse(["--host-role", role, "--root", root] + extra).seededFault)
        } catch {
            return .failure(error)
        }
    }

    /// Each name is its fault on the host it acts in: a fixture's or the agent-access host's on an agent host serving
    /// the fixtures, `missing-audit-row` on production's catalog too, `unenforced-scope` on an app host with or without
    /// agent access; no option is no fault. An unknown name, a fixture's fault on production's catalog, a fixture's or
    /// the agent-access host's fault without agent access (on an app host too) and the app host's fault on an agent
    /// host are refused.
    @Test func seededFaultsNeedTheCatalogThatServesThem() throws {
        // Arrange
        let fixtures = ["--agent-access", "fixtures", "--access-port", "any"]
        let production = ["--agent-access", "on", "--access-port", "any"]
        let roles: [SeededFault: String] = [.unenforcedScope: "app"]

        // Act
        let named = try SeededFault.allCases.map { fault throws in
            try Self.seeded(fixtures + ["--seeded-fault", fault.rawValue], role: roles[fault] ?? "agent")
        }
        let none = try Self.seeded(fixtures)
        let appFaultWithoutAccess = try Self.seeded(["--seeded-fault", "unenforced-scope"], role: "app")
        let appFaultOnAgent = try Self.seeded(fixtures + ["--seeded-fault", "unenforced-scope"])
        let fixtureFaultOnPlainApp = try Self.seeded(["--seeded-fault", "wrong-annotation"], role: "app")
        let hostFaultOnProduction = try Self.seeded(production + ["--seeded-fault", "missing-audit-row"])
        let unknown = try Self.seeded(fixtures + ["--seeded-fault", "no-such-fault"])
        let fixtureFaultOnProduction = try Self.seeded(production + ["--seeded-fault", "leaked-token"])
        let withoutAccess = try Self.seeded(["--seeded-fault", "missing-audit-row"])

        // Assert
        #expect(named == SeededFault.allCases.map { .success($0) })
        #expect(none == .success(nil))
        #expect(hostFaultOnProduction == .success(.missingAuditRow))
        #expect(unknown == .failure(.malformed("--seeded-fault", "no-such-fault")))
        #expect(fixtureFaultOnProduction == .failure(.malformed("--seeded-fault", "leaked-token needs --agent-access fixtures")))
        #expect(withoutAccess == .failure(.malformed("--seeded-fault", "needs --agent-access on or fixtures")))
        #expect(appFaultWithoutAccess == .success(.unenforcedScope))
        #expect(appFaultOnAgent == .failure(.malformed("--seeded-fault", "unenforced-scope needs --host-role app")))
        #expect(fixtureFaultOnPlainApp == .failure(.malformed("--seeded-fault", "needs --agent-access on or fixtures")))
    }

    /// A fixture's fault serves the same tools in the same order, each the catalog's checks admit: the schema mismatch
    /// lists `fixture_device_preference` exactly as the fixture does (only its answers break the schema), the leaked
    /// token changes `fixture_numbers`' listing alone (its cursor and limit are its own fields), the wrong annotation
    /// changes `fixture_step`'s declared effect alone; a host fault and no fault serve the catalog as it is.
    @Test func fixtureFaultsReplaceOnlyTheirFixture() throws {
        // Arrange
        let plain = try AccessCatalog(entries: HostAccessCatalog.withFixtures.entries).descriptors
        let relisted: [SeededFault: String] = [.leakedToken: "fixture_numbers"]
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
            #expect(changed[fault] == relisted[fault].map { [$0] } ?? [], "\(fault)")
            #expect(reannotated[fault] == annotated[fault].map { [$0] } ?? [], "\(fault)")
        }
        #expect(unseeded == plain.map(\.name))
    }

    /// With the trigger in `agent.sqlite`, a call's `succeeded` row and a read's `counted` row never land, while a
    /// failure, a refusal and an approval event do, and nothing is reported as failing.
    @Test func missingAuditRowDropsOnlySuccessfulCalls() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "seeded-audit"))
        let store = try await AgentStatusStore.open(paths, profile: .host)
        try await SeededFault.seed(.missingAuditRow, into: paths, profile: .host)
        let client = try ClientKey(bytes: Array(repeating: 0xA7, count: 16))
        let listed: [ActivityOutcome] = [.succeeded, .failed(code: "invalid_argument"), .refused(code: "scope_insufficient"), .approval(event: "approved", scope: nil)]

        // Act
        for outcome in listed {
            _ = try await store.appendActivity(ActivityRecord(client: client, account: nil, tool: "fixture_numbers", outcome: outcome, operation: nil, at: nil))
        }
        let read = ActivityRecord(client: client, account: nil, tool: "fixture_numbers", outcome: .counted, operation: nil, at: nil)
        try await store.countActivity(read, aggregate: ActivityAggregate(read, conversation: nil))
        let stored = try await store.activity(after: 0, limit: 100).compactMap(\.outcome)

        // Assert
        #expect(stored == [.failed(code: "invalid_argument"), .refused(code: "scope_insufficient"), .approval(event: "approved", scope: nil)])
    }
}
