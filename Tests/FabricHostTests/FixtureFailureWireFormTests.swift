import FabricAgentAccess
import FabricAgentAccessFixtures
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// AA-T9's fixture legs (agent access 10.2, 18): every domain failure a fixture tool registers, and every failure reason
/// a kind of the fixture host's table registers, renders code first with its error object, its sentence holding nothing
/// but its literal text and the typed values thrown: the user's own account, a number and a gate fact. Here rather than
/// in FabricAgentAccessTests, which cannot link `FabricAgentAccessFixtures`. The suites iterate the registries
/// (`FixtureCatalog`'s tools, and the kind table of a host started with `--registrations fixtures`), so a fixture or kind
/// registered later is rendered with no edit here.
@Suite(.scratchDirectory)
struct FixtureFailureWireFormTests {
    /// The user's own account the failures are thrown under.
    private static let own = "@alice:example.org"

    /// Each registered domain failure of each fixture tool, thrown with the user's own account, a number and a fact,
    /// answers an `isError` result whose one text block is its code, a colon and its template with exactly those values
    /// in its slots, and whose `_meta["app.fabric/error"]` is `{code, retryable}` as registered; `fixture_fail`'s
    /// `fixture_refused` is among them.
    @Test func everyFixtureDomainFailureRendersItsCodeFirst() throws {
        // Arrange
        let production = Set(try AccessCatalog(entries: HostAccessCatalog.production.entries).descriptors.map(\.name))
        let fixtures = try AccessCatalog(entries: HostAccessCatalog.withFixtures.entries).descriptors.filter { !production.contains($0.name) }
        let registrations = fixtures.flatMap(\.domainFailures.registrations)
        let accounts = OwnAccounts([try UserId(Self.own)])
        let checked = try #require(CheckedIdentifier(Self.own))
        let account = try #require(OwnIdentifier(checked, among: accounts))
        let values = FailureValues(account: account, number: 7, fact: GateFact(text: "spec:v1.16"))

        // Act
        let bodies = registrations.map { $0.thrown(filling: values).resultBody }

        // Assert
        #expect(registrations.map(\.code.rawValue).contains("fixture_refused"))
        #expect(bodies.map(\.status) == Array(repeating: .error, count: registrations.count))
        #expect(bodies.map(\.content) == registrations.map { registration -> [ContentBlock] in
            [.text("\(registration.code.rawValue): \(Self.expected(registration.template))")]
        })
        #expect(
            bodies.map { $0.meta["app.fabric/error"] }
                == registrations.map { registration -> JSONValue? in
                    ["code": .string(registration.code.rawValue), "retryable": .bool(registration.retryable)]
                })
    }

    /// Each failure reason of each kind the fixture host registers (the `accessKinds` of the release
    /// `FabricHost --registrations fixtures` parses to, which every agent-access kind table of that host is built from:
    /// production's kinds, then the fixture kinds of `FixtureRegistrations`) renders into a failed report whose
    /// `failure` is `{code, retryable, message}` as registered: a snake_case code, and a sentence of Fabric's that is not
    /// empty and names no Matrix identifier. `fixture.access.step`'s `fixture_refused` is among them.
    @Test func everyFixtureHostKindFailureReasonRendersItsCodeFirst() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "fixture-host").path(percentEncoded: false)
        let host = try HostOptions.parse(
            ["--host-role", "agent", "--root", root, "--agent-access", "fixtures", "--access-port", "any", "--registrations", "fixtures"])
        let registrations = host.registrations.accessKinds
        let reasons = registrations.flatMap(\.failureReasons)
        let handle = OperationHandle(CommandID.random())

        // Act
        var failures: [JSONValue?] = []
        for reason in reasons {
            let report = try await OperationReports.report(handle, tool: "fixture_step", status: .failed(.registered(reason))) {
                _ async throws(ToolError) -> CatalogOutcome in throw .internalFault(FaultReference(random: 0))
            }
            failures.append(report.schemaJSON().objectValue["failure"])
        }

        // Assert
        #expect(try host.registrations.accessKindTable().commandKinds == Set(registrations.map(\.commandKind)))
        #expect(registrations.map(\.commandKind).contains(FixtureStepCommand.kind))
        #expect(reasons.map(\.code).contains("fixture_refused"))
        #expect(
            failures
                == reasons.map { reason -> JSONValue? in
                    ["code": .string(reason.code), "retryable": .bool(reason.retry == .mayRetry), "message": .string(reason.sentence)]
                })
        #expect(reasons.filter { !Self.isSnakeCase($0.code) }.map(\.code) == [])
        #expect(reasons.filter { $0.sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map(\.code) == [])
        #expect(reasons.filter { Self.namesAnIdentifier($0.sentence) }.map(\.code) == [])
    }

    /// `template` with the values both tests throw in its slots.
    private static func expected(_ template: FailureTemplate) -> String {
        template.parts.map { part in
            switch part {
            case .text(let text): text
            case .slot(.account): own
            case .slot(.number): "7"
            case .slot(.fact): "spec:v1.16"
            }
        }.joined()
    }

    /// Whether `code` is a wire code: lowercase words joined by underscores.
    private static func isSnakeCase(_ code: String) -> Bool {
        code.range(of: "^[a-z][a-z0-9]*(_[a-z0-9]+)*$", options: .regularExpression) != nil
    }

    /// Whether `sentence` holds something shaped like a Matrix user, room or event ID or an alias.
    private static func namesAnIdentifier(_ sentence: String) -> Bool {
        sentence.range(of: "[@!$#][^\\s:]+:[A-Za-z0-9.\\-\\[\\]]+", options: .regularExpression) != nil
    }
}

extension JSONValue {
    /// The members of an object, empty for any other value.
    fileprivate var objectValue: JSONObject {
        guard case .object(let object) = self else {
            return [:]
        }
        return object
    }
}
