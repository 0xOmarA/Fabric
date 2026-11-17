import FabricAPI
import FabricCore
import FabricCrypto
import FabricMedia
import FabricProtocol
import FabricTestTime
import Foundation
import Testing

/// Raising the automatic download limit follows every picture again: the row's view under the new limit subscribes
/// before the view under the old limit is released (`RepositoryMediaInterest.limitChanged`). A picture that waited for
/// Load under the old limit starts under the new one whatever order the repository keeps the two views in (FabricUI's
/// `ImageLoadingCauseTests.raisingTheLimitLoadsAPictureWaitingForLoad(room:)` failed in the lead's merge check on
/// 2026-11-17 with no request at all). Each round is a new picture, and the repository's views of earlier rounds shift
/// the identifiers of the two, so their order in the repository's table differs from round to round within one run.
@Suite
struct RaisedLimitOrderTests {
    @Test func aRaisedLimitStartsAWaitingOriginalWhileTheOldLimitsViewIsStillThere() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let declared = DeclaredByteCount.valid(try ByteCount(3 << 20))
            var stuck: [Int] = []
            var kept: [MediaSubscription] = []

            for round in 0..<16 {
                let fixture = try encryptAttachment(ImageFixtures.png(width: 8, height: 6))
                let name = "raised-\(round)"
                harness.transfers.answer(RepositoryHarness.downloadPath(name), with: .bytes(fixture.ciphertext))
                let key = try MediaResourceKey(
                    source: .encrypted(EncryptedFileRef(uri: try RepositoryHarness.uri(name), encryption: fixture.encryption)), variant: .original)
                func request(limit: Int64) throws -> MediaRequest {
                    MediaRequest(
                        key: key, role: .content, target: .file, priority: .visible, demand: .automaticUpTo(try ByteCount(limit), declared: declared))
                }
                let old = await harness.repository.subscribe(try request(limit: 1 << 20), for: MediaConsumer())
                await harness.time.settle()

                // Act
                let new = await harness.repository.subscribe(try request(limit: 20 << 20), for: MediaConsumer())
                await harness.repository.release(old)
                await harness.time.settle()
                kept.append(new)

                if !harness.transfers.requests.contains(RepositoryHarness.downloadPath(name)) {
                    stuck.append(round)
                }
            }
            for subscription in kept {
                await harness.repository.release(subscription)
            }

            // Assert
            #expect(stuck.isEmpty, "rounds whose original was never asked for although the raised limit allows it: \(stuck)")
        }
    }
}
