import FabricCore
import FabricE2EE
import FabricNotify
import FabricPlatform
import FabricRuntime
import FabricStore
import FabricSync
import Foundation
import Synchronization
import Testing

// The check reads `LogTap`, which exists in debug builds only (backbone 7.6).
#if DEBUG
/// The line both roles log for every notification response (PN 1.8.7; backbone 7.2, 7.3) names what the router did and
/// never the destination: an agent-access step's notification carries the step's secret token, which Fabric stores only
/// as a hash, and a click on it opens a URL holding that token.
@MainActor
struct NotificationResponseLogTests {
    /// A click on an agent-access step notice is handled and logged as `activated(destination)`: the line holds none of
    /// the token's bytes, as hex digits or as the numbers `String(describing:)` printed.
    @Test func handledResponseLineNamesTheOutcomeAndNotTheStepsToken() async throws {
        // Arrange
        let token = ActivationBytes(bytes: Array(0xC0...0xCF))!
        let url = ActivationURL(.agentAccess(.step(step: ActivationBytes(bytes: Array(repeating: 7, count: 16))!, token: token)))
        let delivered = DeliveredResponse(
            identifier: try NotificationIdentifier("fab1.a.step.4242"), category: .known(.agentStep), action: .defaultClick, activation: .present(url.text))
        let delegate = NotificationResponseDelegate(
            router: NotificationResponseRouter(routing: .ui(IgnoredNavigation()), resolver: NoDestinations(), submitters: NoInboxes()))

        // Act
        let lines = await LogTap.listen { tap in
            let outcome = await delegate.respond(delivered)
            #expect(outcome == .activated(.url(url)))
            return tap.records.filter { $0.category == .notifications && $0.text.hasPrefix("handled a notification response") }
        }

        // Assert
        let hex = token.bytes.map { String($0, radix: 16) }.joined()
        #expect(lines.map(\.text).contains("handled a notification response: activated(destination)"))
        #expect(lines.allSatisfy { !$0.text.contains(hex) && !$0.text.contains("192, 193, 194") }, "lines: \(lines.map(\.text))")
    }
}

/// Navigation that does nothing.
private struct IgnoredNavigation: ActivationHandler {
    /// Nothing.
    func navigate(to target: ActivationTarget) async {}
}

/// No account has an inbox.
private struct NoInboxes: ResponseSubmitters {
    /// None.
    func submitter(for account: AccountKey) async -> SubmitterLookup { .unavailable }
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
#endif
