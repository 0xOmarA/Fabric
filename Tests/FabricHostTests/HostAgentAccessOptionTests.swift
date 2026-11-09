import FabricAgentAccess
import FabricAgentAccessFixtures
@testable import FabricHostKit
import FabricRuntime
import FabricWork
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `--agent-access off|on|fixtures`, `--access-port` and `--rate-limits lifted` (agent access 17.3, W12.7e's and W12.7f's
/// parts): `on` serves the production composition on the loopback port and needs it, `fixtures` serves production's
/// catalog followed by the fixtures' and needs it too; the port or the rate limits without a server, an unknown choice
/// and a port that is no port are refused (`any` lets the system pick one) with the option's name; nothing given is
/// `off`.
@Suite(.scratchDirectory)
struct HostAgentAccessOptionTests {
    /// The options of an agent host with `extra`.
    private static func parse(_ extra: [String]) throws -> HostOptions {
        let root = try TestScratch.newFolder(named: "options").path(percentEncoded: false)
        return try HostOptions.parse(["--host-role", "agent", "--root", root] + extra)
    }

    /// Why an agent host with `extra` is refused, or `nil`.
    private static func refusal(_ extra: [String]) throws -> HostOptionError? {
        let root = try TestScratch.newFolder(named: "refused").path(percentEncoded: false)
        do {
            _ = try HostOptions.parse(["--host-role", "agent", "--root", root] + extra)
            return nil
        } catch {
            return error
        }
    }

    /// No option is `off`; `on` with a port serves on it with the standard limits, and `lifted` lifts them.
    @Test func agentAccessOnServesOnItsPort() throws {
        // Arrange
        let none: [String] = []
        let on = ["--agent-access", "on", "--access-port", "4321"]
        let lifted = on + ["--rate-limits", "lifted"]

        // Act
        let choices = try [none, on, lifted].map { arguments throws in try Self.parse(arguments).agentAccess }

        // Assert
        #expect(
            choices == [.off, .on(port: .fixed(4321), rates: .standard, catalog: .production), .on(port: .fixed(4321), rates: .lifted, catalog: .production)])
    }

    /// `--access-port any` lets the system pick a free port, so no test reserves one another process could take first.
    @Test func anyAccessPortLetsTheSystemPick() throws {
        // Arrange
        let arguments = ["--agent-access", "on", "--access-port", "any"]

        // Act
        let choice = try Self.parse(arguments).agentAccess

        // Assert
        #expect(choice == .on(port: .anyFree, rates: .standard, catalog: .production))
    }

    /// `fixtures` serves production's entries followed by every fixture's, so a fixture host lists each production tool
    /// and every fixture after them in `FixtureCatalog`'s order, and takes a port and the lifted limits as `on` does.
    @Test func agentAccessFixturesServesProductionThenTheFixtures() throws {
        // Arrange
        let arguments = ["--agent-access", "fixtures", "--access-port", "any", "--rate-limits", "lifted"]
        let production = try AccessCatalog(entries: HostAccessCatalog.production.entries).descriptors.map(\.name)

        // Act
        let choice = try Self.parse(arguments).agentAccess
        let served = try AccessCatalog(entries: HostAccessCatalog.withFixtures.entries).descriptors.map(\.name)

        // Assert
        #expect(choice == .on(port: .anyFree, rates: .lifted, catalog: .withFixtures))
        #expect(
            served == production + [
                "fixture_numbers", "fixture_fail", "fixture_step", "fixture_misclassed", "fixture_device_preference", "fixture_whoami",
                "fixture_gated", "fixture_room_gated", "fixture_moderate", "fixture_tally", "fixture_command", "fixture_long", "fixture_raise",
                "fixture_confirm", "fixture_post_step", "fixture_upload",
            ])
    }

    /// `--registrations fixtures` registers the fixture kinds after this build's (CR-W12-113): agent access's kind
    /// table gains `fixture.access.step` with its cancel kind, `fixture.access.compare` and `fixture.access.stage`, the cancel route cancels a held fixture run, and the kit's
    /// `.claudeCode` test identity takes custom-scheme URLs; `current` and `next` keep this build's table, production's
    /// cancel values and no extra identity, and nothing given is `current`.
    @Test func registrationsFixturesAddsTheFixtureKindsAndLeavesCurrentAndNext() throws {
        // Arrange
        let choices: [[String]] = [[], ["--registrations", "current"], ["--registrations", "next"], ["--registrations", "fixtures"]]
        let production = try RegisteredKinds(AgentAccessKinds.registrations).commandKinds

        // Act
        let releases = try choices.map { arguments throws in try Self.parse(arguments).registrations }
        let kinds = try releases.map { release throws in try release.accessKindTable().commandKinds.subtracting(production) }
        let cancellable = releases.map { $0.accessCancels.cancellableKinds.map(\.rawValue).sorted() }
        let identities = releases.map(\.accessURLIdentities)

        // Assert
        #expect(releases == [.current, .current, .next, .adding(FixtureRegistrations.additions)])
        #expect(kinds.map { $0.map(\.rawValue).sorted() } == [[], [], [], ["fixture.access.cancelStep", "fixture.access.compare", "fixture.access.stage", "fixture.access.step"]])
        #expect(cancellable == [["sync.sendRoomEvent"], ["sync.sendRoomEvent"], ["sync.sendRoomEvent"], ["fixture.access.step", "sync.sendRoomEvent"]])
        #expect(identities == [[], [], [], ["com.anthropic.claude-code"]])
        #expect(try Self.refusal(["--registrations", "fixture"]) == .malformed("--registrations", "fixture"))
    }

    /// A listener on `any` binds a real loopback port and answers it, which `accessListening` reports.
    @Test func anyPortListenerAnswersTheBoundPort() async throws {
        // Arrange
        let listener = try HostAccessListener(port: .anyFree)

        // Act
        let bound = try await listener.start()
        listener.stop()

        // Assert
        #expect(bound > 0)
    }

    /// `on` or `fixtures` without a port, a port or limits without a server, an unknown choice, an unknown limit and a bad
    /// port are refused.
    @Test func incompleteOrUnknownChoicesAreRefused() throws {
        // Arrange
        let cases: [[String]] = [
            ["--agent-access", "on"], ["--access-port", "4321"], ["--rate-limits", "lifted"], ["--agent-access", "fixture", "--access-port", "4321"],
            ["--agent-access", "on", "--access-port", "4321", "--rate-limits", "none"], ["--agent-access", "on", "--access-port", "port"],
            ["--agent-access", "on", "--access-port", "0"], ["--agent-access", "fixtures"],
        ]

        // Act
        let refusals = try cases.map { arguments throws in try Self.refusal(arguments) }

        // Assert
        #expect(
            refusals == [
                .missing("--access-port"), .malformed("--access-port", "needs --agent-access on"), .malformed("--rate-limits", "lifted"),
                .malformed("--agent-access", "fixture"), .malformed("--rate-limits", "none"), .malformed("--access-port", "port"),
                .malformed("--access-port", "0"), .missing("--access-port"),
            ])
    }
}
