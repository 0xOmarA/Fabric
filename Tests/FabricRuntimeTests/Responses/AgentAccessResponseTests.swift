import FabricCore
import FabricE2EE
import FabricNotify
import FabricRuntime
import FabricStore
import FabricSync
import Synchronization
import Testing

/// The agent-access routes of the shared response decoding and the router (agent access 4.4 step 4, 4.7; CR-W14-29): a
/// click on a `fab1.a.` notice opens the URL it carries in either role, submitting nothing, and a dismissal does
/// nothing.
@MainActor
struct AgentAccessResponseTests {
    /// A request notice's URL.
    private static let url = ActivationURL(
        .agentAccess(.request(code: ActivationRequestCode("K7Q-42F")!, token: ActivationBytes(bytes: Array(repeating: 0xA5, count: 16))!)))

    /// A delivered response to a request notice with `action`.
    private static func delivered(_ action: ResponseAction) throws -> DeliveredResponse {
        DeliveredResponse(
            identifier: try NotificationIdentifier("fab1.a.request.0707"), category: .known(.agentRequest), action: action, activation: .present(url.text))
    }

    /// The click decodes as the agent-access URL.
    @Test func clickDecodesAsTheNoticesUrl() async throws {
        // Arrange
        let response = try Self.delivered(.defaultClick)

        // Act
        let decoded = NotificationResponse.decode(response)

        // Assert
        #expect(decoded == .agentAccess(Self.url))
    }

    /// A dismissal decodes as nothing to do.
    @Test func dismissalDoesNothing() throws {
        // Arrange
        let response = try Self.delivered(.dismissed)

        // Act
        let decoded = NotificationResponse.decode(response)

        // Assert
        #expect(decoded == .dismissed)
    }

    /// The router opens a click's URL in the UI role through its navigation, submitting no command.
    @Test func routerOpensTheClickedNoticesUrl() async throws {
        // Arrange
        let navigation = RecordedNavigation()
        let submitters = CountedSubmitters()
        let router = NotificationResponseRouter(routing: .ui(navigation), resolver: NoDestinations(), submitters: submitters)

        // Act
        let outcome = await router.handle(try Self.delivered(.defaultClick))

        // Assert
        #expect(outcome == .activated(.url(Self.url)))
        #expect(navigation.targets == [.url(Self.url)])
        #expect(submitters.lookups == 0)
    }

    /// The router does nothing for a dismissed notice: no navigation and no command.
    @Test func routerDoesNothingForADismissedNotice() async throws {
        // Arrange
        let navigation = RecordedNavigation()
        let submitters = CountedSubmitters()
        let router = NotificationResponseRouter(routing: .ui(navigation), resolver: NoDestinations(), submitters: submitters)

        // Act
        let outcome = await router.handle(try Self.delivered(.dismissed))

        // Assert
        #expect(outcome == .nothing)
        #expect(navigation.targets.isEmpty)
        #expect(submitters.lookups == 0)
    }
}

/// The UI role's navigation, recorded.
private final class RecordedNavigation: ActivationHandler {
    /// The targets navigated to, in order.
    private let recorded = Mutex<[ActivationTarget]>([])

    /// The targets so far.
    var targets: [ActivationTarget] {
        recorded.withLock { $0 }
    }

    /// Records `target`.
    func navigate(to target: ActivationTarget) async {
        recorded.withLock { $0.append(target) }
    }
}

/// No inbox, counting the router's lookups.
private final class CountedSubmitters: ResponseSubmitters {
    /// The number of lookups.
    private let count = Mutex(0)

    /// The lookups so far.
    var lookups: Int {
        count.withLock { $0 }
    }

    /// Counts the lookup; no account has an inbox here.
    func submitter(for account: AccountKey) async -> SubmitterLookup {
        count.withLock { $0 += 1 }
        return .unavailable
    }
}

/// A store that resolves nothing: an agent-access click needs none of it.
private struct NoDestinations: DestinationResolving {
    /// Nothing.
    func room(_ nid: RoomNid, of account: AccountKey) async -> Resolved<RoomId> { .unresolvable }
    /// Nothing.
    func event(_ nid: EventNid, of account: AccountKey) async -> Resolved<EventId> { .unresolvable }
    /// Public receipts (`m.read`).
    func receiptKind(of account: AccountKey) async -> OwnReceiptKind? { .read }
    /// Nothing.
    func call(invite nid: EventNid, of account: AccountKey) async -> Resolved<RingingCall> { .unresolvable }
    /// Nothing.
    func verificationFlow(_ digest: AlertKeyDigest, of account: AccountKey) async -> Resolved<FlowID> { .unresolvable }
}
