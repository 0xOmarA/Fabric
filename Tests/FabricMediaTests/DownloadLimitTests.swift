import FabricAPI
import FabricCore
import FabricMedia
import FabricProtocol
import FabricTestTime
import Foundation
import Testing

/// Every download the media repository starts (the timeline's media and avatars, and Save to File, which saves the
/// downloaded original) carries the server's upload limit as the stored facts say it now, and the fallback while they
/// do not say one (hostile-input audit A11): FabricNet bounds the download at that limit plus a mebibyte, or at 4 GiB,
/// which `ResponseBoundsTests` cuts one byte past.
struct DownloadLimitTests {
    /// With the facts unknown the download carries no advertised limit; once they advertise 1,000 bytes, the next
    /// download carries it.
    @Test func mediaDownloadsCarryTheServersLimitOrTheFallback() async throws {
        let limit = DownloadLimitSource(.unadvertised)
        try await RepositoryHarness.with(downloadLimit: limit) { harness in
            // Arrange
            let first = try RepositoryHarness.uri("before-facts")
            let second = try RepositoryHarness.uri("after-facts")
            harness.transfers.answer(RepositoryHarness.downloadPath("before-facts"), with: .bytes(ImageFixtures.png(width: 8, height: 8)))
            harness.transfers.answer(RepositoryHarness.downloadPath("after-facts"), with: .bytes(ImageFixtures.png(width: 8, height: 8)))

            // Act
            _ = await firstState(of: await harness.repository.subscribe(try Self.request(first), for: MediaConsumer()), where: isReady)
            limit.use(DownloadLimit(.known(MediaConfig(uploadSize: 1_000))))
            _ = await firstState(of: await harness.repository.subscribe(try Self.request(second), for: MediaConsumer()), where: isReady)

            // Assert
            #expect(harness.transfers.limits == [.unadvertised, .advertised(bytes: 1_000)])
        }
    }

    /// Facts that are known but state no upload size, or that are not known, give the fallback, never a limit of zero.
    @Test func factsWithoutAnUploadSizeGiveTheFallback() {
        // Arrange
        let facts: [Knowledge<MediaConfig>] = [.known(MediaConfig(uploadSize: nil)), .unknown(.notYetLoaded), .known(MediaConfig(uploadSize: 52_428_800))]

        // Act
        let limits = facts.map(DownloadLimit.init)

        // Assert
        #expect(limits == [.unadvertised, .unadvertised, .advertised(bytes: 52_428_800)])
    }

    /// The original of `uri`, wanted for an image.
    static func request(_ uri: MxcUri) throws -> MediaRequest {
        MediaRequest(
            key: try MediaResourceKey(source: .plain(uri), variant: .original), role: .content, target: .image(try TargetPixels(8)),
            priority: .visible, demand: .automatic)
    }
}
