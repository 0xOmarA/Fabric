import FabricAgentAccess
@testable import FabricHostKit
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `--agent-access off|on`, `--access-port` and `--rate-limits lifted` (agent access 17.3, W12.7e's part): `on` serves
/// the production composition on the loopback port and needs it; the port or the rate limits without `on`, an unknown
/// choice and a port that is no port are refused (`any` lets the system pick one) with the option's name; nothing given is `off`.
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
        #expect(choices == [.off, .on(port: .fixed(4321), rates: .standard), .on(port: .fixed(4321), rates: .lifted)])
    }

    /// `--access-port any` lets the system pick a free port, so no test reserves one another process could take first.
    @Test func anyAccessPortLetsTheSystemPick() throws {
        // Arrange
        let arguments = ["--agent-access", "on", "--access-port", "any"]

        // Act
        let choice = try Self.parse(arguments).agentAccess

        // Assert
        #expect(choice == .on(port: .anyFree, rates: .standard))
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

    /// `on` without a port, a port or limits without `on`, an unknown choice, an unknown limit and a bad port are refused.
    @Test func incompleteOrUnknownChoicesAreRefused() throws {
        // Arrange
        let cases: [[String]] = [
            ["--agent-access", "on"], ["--access-port", "4321"], ["--rate-limits", "lifted"], ["--agent-access", "fixtures", "--access-port", "4321"],
            ["--agent-access", "on", "--access-port", "4321", "--rate-limits", "none"], ["--agent-access", "on", "--access-port", "port"],
            ["--agent-access", "on", "--access-port", "0"],
        ]

        // Act
        let refusals = try cases.map { arguments throws in try Self.refusal(arguments) }

        // Assert
        #expect(
            refusals == [
                .missing("--access-port"), .malformed("--access-port", "needs --agent-access on"), .malformed("--rate-limits", "lifted"),
                .malformed("--agent-access", "fixtures"), .malformed("--rate-limits", "none"), .malformed("--access-port", "port"),
                .malformed("--access-port", "0"),
            ])
    }
}
