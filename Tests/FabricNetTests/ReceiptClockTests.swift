import FabricAPI
import FabricCore
import FabricNet
import FabricTestTime
import Testing

/// The instants that stamp `Received.receivedAt` (backbone 3.7, CR-W6-4): observation windows and times since receipt are
/// differences of these instants, so they must move with the injected clock a test or a host drives, never with the
/// system clock behind it.
struct ReceiptClockTests {
    /// Two reads 130 s apart on the injected clock (and microseconds apart in real time) are received 130 s apart,
    /// which is what makes a sync window over 120 s observable without waiting 130 real seconds.
    @Test func receiptsMoveWithTheInjectedContinuousClock() async throws {
        // Arrange
        let fixture = try CoordinatorFixture(responder: Self.versions)
        let first = try await fixture.coordinator.read(GetVersions(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        await fixture.advance(by: .seconds(130))

        // Act
        let second = try await fixture.coordinator.read(GetVersions(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))

        // Assert
        #expect(first.receivedAt.duration(to: second.receivedAt) == .seconds(130))
    }

    /// A coordinator whose deadlines run on one clock and whose receipts are stamped on the process's clock (a test host,
    /// an accelerated agent) stamps them on the process's clock: the deadline clock's movement never shows in a window.
    @Test func receiptsFollowTheProcessClockRatherThanTheDeadlineClock() async throws {
        // Arrange
        let deadlines = ManualTimeSource()
        let process = ManualTimeSource()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: FixedAccounts(homeservers: [account: try HomeserverURL(validating: "https://matrix.fabric.test")]),
                credentials: ScriptedCredentials(), transport: ScriptedTransport(responder: Self.versions), time: deadlines.timeSource,
                receipts: process.timeSource, jitter: .none, backstops: .following(deadlines.timeSource), spill: .memoryOnly))
        let options = ReadOptions(base: SendOptions(priority: .userInitiated, trace: .random()))
        let first = try await coordinator.read(GetVersions(), scope: .account(account), options: options)
        await deadlines.advance(by: .seconds(5))
        await process.advance(by: .seconds(600))

        // Act
        let second = try await coordinator.read(GetVersions(), scope: .account(account), options: options)

        // Assert
        #expect(first.receivedAt.duration(to: second.receivedAt) == .seconds(600))
    }

    /// Answers `/versions` at once.
    private static let versions: @Sendable (TransportRequest) -> ScriptedReply? = { _ in
        .respond(status: 200, headers: ["Content-Type": "application/json"], body: Array(#"{"versions":["v1.11"]}"#.utf8))
    }
}
