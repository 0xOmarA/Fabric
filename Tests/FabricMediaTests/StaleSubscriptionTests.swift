import FabricAPI
import FabricCore
import FabricCrypto
import FabricMedia
import FabricProtocol
import FabricTestTime
import Foundation
import Testing

/// A subscription that reaches the repository after its view went counts for nothing (`SubscriptionStanding`): no
/// interest, no permission, its states end at once, and its release does nothing. Here the order is forced: one view
/// waits for Load, then a gone view's subscription arrives under a limit that would allow the original.
@Suite
struct StaleSubscriptionTests {
    @Test func aSubscriptionWhoseViewWasReplacedCountsForNothing() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let fixture = try encryptAttachment(ImageFixtures.png(width: 8, height: 6))
            harness.transfers.answer(RepositoryHarness.downloadPath("stale"), with: .bytes(fixture.ciphertext))
            let key = try MediaResourceKey(
                source: .encrypted(EncryptedFileRef(uri: try RepositoryHarness.uri("stale"), encryption: fixture.encryption)), variant: .original)
            let declared = DeclaredByteCount.valid(try ByteCount(3 << 20))
            func request(limit: Int64) throws -> MediaRequest {
                MediaRequest(key: key, role: .content, target: .file, priority: .visible, demand: .automaticUpTo(try ByteCount(limit), declared: declared))
            }
            let replaced = SubscriptionStanding()
            let current = SubscriptionStanding()
            let waiting = await harness.repository.subscribe(try request(limit: 0), for: MediaConsumer(), while: current)
            await harness.time.settle()
            replaced.end()

            // Act
            let stale = await harness.repository.subscribe(try request(limit: 20 << 20), for: MediaConsumer(), while: replaced)
            await harness.time.settle()
            var staleStates: [MediaFetchState] = []
            for await state in stale.states {
                staleStates.append(state)
            }
            await harness.repository.release(stale)
            await harness.time.settle()
            let shown = await firstState(of: waiting, where: isFailed)

            // Assert
            #expect(harness.transfers.requests.isEmpty, "the replaced view's limit fetched: \(harness.transfers.requests)")
            #expect(staleStates.isEmpty, "the replaced view's subscription ends at once: \(staleStates)")
            #expect(shown == .failed(.awaitingUserAction(declared), .onUserAction), "the row's view still waits for Load: \(String(describing: shown))")
            await harness.repository.release(waiting)
        }
    }
}
