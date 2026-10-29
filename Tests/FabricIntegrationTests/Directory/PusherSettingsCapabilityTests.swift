import FabricAppRole
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Settings › Notifications' pushers through the app's production composition against tuwunel (`pusher.yaml`; DC 12.1;
/// CR-W12-85): the list and the removal come from the `AccountSurface` the window opens, and the pusher is registered
/// by another client of the same user talking to the server directly.
///
/// Nothing waits on a clock: the removal is known to be done once the account's store shows its intent succeeded,
/// read after each of the account's commits (`CommitWait`).
@MainActor
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1))
struct PusherSettingsCapabilityTests {
    /// A pusher another client registered is listed by the surface with its app and device names, and its removal,
    /// recorded through the surface as the Remove button does, deletes it on the server: the next list is empty.
    @Test func surfaceListsAndRemovesAnotherClientsPusher() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "a84-pushers"), user: "alice") { scenario in
            // Arrange
            let surface = scenario.surface
            _ = try await scenario.instance.request(
                RawAdminRequest(
                    method: .post, path: "/_matrix/client/v3/pushers/set",
                    body: [
                        "pushkey": "phone-key-1", "kind": "http", "app_id": "org.example.phone", "app_display_name": "Phone App",
                        "device_display_name": "Alice's Phone", "lang": "en", "data": ["url": "https://push.example.org/_matrix/push/v1/notify"],
                    ]),
                as: scenario.user)
            let listed = try await surface.pushers.list(trace: TraceID.random())
            let pusher = try #require(listed.first)

            // Act
            let receipt = try await surface.pushers.remove(pusher)
            let succeeded = try await Self.ended(IntentID(receipt.id), surface: surface)
            let after = try await surface.pushers.list(trace: TraceID.random())

            // Assert
            #expect(succeeded)
            #expect(listed.map(\.appId) == ["org.example.phone"])
            #expect(pusher.deviceName == UserText("Alice's Phone"))
            #expect(after.isEmpty)
        }
    }

    /// How `intent` ended, read now and after each commit the surface's feed relays: `true` once it succeeded (its row
    /// is kept for display), `false` once it failed; before the owner imported the command there is no row yet.
    private static func ended(_ intent: IntentID, surface: AccountSurface) async throws -> Bool {
        let readers = surface.readers
        let ended = await CommitWait.until(feed: surface.feed) { () async -> Bool? in
            let header = try? await readers.read { snapshot throws(StoreFailure) in try IntentRecords.header(of: intent, in: snapshot) }.value
            guard case .some(.found(let row)) = header else {
                return nil
            }
            switch row.state {
            case .succeeded: return true
            case .failed, .cancelled: return false
            case .pending, .awaitingObservation, .parked: return nil
            }
        }
        guard let ended else {
            throw CapabilityWaitError.stoppedWaiting("the removal's intent")
        }
        return ended
    }
}
