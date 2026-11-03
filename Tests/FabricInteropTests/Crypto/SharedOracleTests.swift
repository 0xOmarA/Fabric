import FabricJSON
import FabricTestHarness
import Testing

/// The EI counterparts run once per test process (`SharedOracles`): a suite that asks for a script another suite
/// already started talks to that process instead of launching its own, so the interop run pays one Python start and
/// one import of vodozemac or nio per script, not one per test.
@Suite(.serialized)
struct SharedOracleTests {
    /// Two bodies in a row ask for the secret-storage driver: both talk to the same process, the second ask launches
    /// none, and that one process answers each body's command (the base58 of "foo").
    @Test func secondSuiteAskingForADriverTalksToTheProcessTheFirstLaunched() async throws {
        // Arrange
        let arguments: JSONValue = ["bytes": "Zm9v"]

        // Act
        let first = try await EIPeer.with(.ssssDriver) { driver in
            OracleUse(processIdentifier: driver.peer.process.processIdentifier, answer: try await driver.send("base58_encode", arguments).decode(String.self, at: "text"))
        }
        let launchesAfterFirst = await SharedOracles.instance.launches(of: .ssssDriver)
        let second = try await EIPeer.with(.ssssDriver) { driver in
            OracleUse(processIdentifier: driver.peer.process.processIdentifier, answer: try await driver.send("base58_encode", arguments).decode(String.self, at: "text"))
        }
        let launchesAfterSecond = await SharedOracles.instance.launches(of: .ssssDriver)

        // Assert
        #expect(second.processIdentifier == first.processIdentifier)
        #expect(launchesAfterFirst >= 1)
        #expect(launchesAfterSecond == launchesAfterFirst)
        #expect([first.answer, second.answer] == ["bQbp", "bQbp"])
    }
}

/// Which process answered one body's command, and what it answered.
private struct OracleUse: Sendable {
    /// The counterpart's process.
    let processIdentifier: Int32
    /// The command's answer: the base58 text of the bytes "foo".
    let answer: String
}
