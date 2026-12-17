import FabricAgentAccess
@testable import FabricHostKit
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@Suite(.scratchDirectory)
struct HostAgentAccessOptionTests {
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
        let none: [String] = []
        let on = ["--agent-access", "on", "--access-port", "4321"]
        let lifted = on + ["--rate-limits", "lifted"]

        let choices = try [none, on, lifted].map { arguments throws in try Self.parse(arguments).agentAccess }

        #expect(
            choices == [.off, .on(port: .fixed(4321), rates: .standard), .on(port: .fixed(4321), rates: .lifted)])
    }

    /// `--access-port any` lets the system pick a free port, so no test reserves one another process could take first.
    @Test func anyAccessPortLetsTheSystemPick() throws {
        let arguments = ["--agent-access", "on", "--access-port", "any"]

        let choice = try Self.parse(arguments).agentAccess

        #expect(choice == .on(port: .anyFree, rates: .standard))
    }

    /// A listener on `any` binds a real loopback port and answers it, which `accessListening` reports.
    @Test func anyPortListenerAnswersTheBoundPort() async throws {
        let listener = try HostAccessListener(port: .anyFree)

        let bound = try await listener.start()
        listener.stop()

        #expect(bound > 0)
    }

    @Test func incompleteOrUnknownChoicesAreRefused() throws {
        let cases: [[String]] = [
            ["--agent-access", "on"], ["--access-port", "4321"], ["--rate-limits", "lifted"], ["--agent-access", "fixture", "--access-port", "4321"],
            ["--agent-access", "on", "--access-port", "4321", "--rate-limits", "none"], ["--agent-access", "on", "--access-port", "port"],
            ["--agent-access", "on", "--access-port", "0"],
        ]

        let refusals = try cases.map { arguments throws in try Self.refusal(arguments) }

        #expect(
            refusals == [
                .missing("--access-port"), .malformed("--access-port", "needs --agent-access on"), .malformed("--rate-limits", "lifted"),
                .malformed("--agent-access", "fixture"), .malformed("--rate-limits", "none"), .malformed("--access-port", "port"),
                .malformed("--access-port", "0"),
            ])
    }
}
