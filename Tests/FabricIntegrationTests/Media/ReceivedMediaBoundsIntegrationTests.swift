import FabricAPI
import FabricCore
import FabricMedia
import FabricProtocol
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// A download bounded by the size its message declares (`ReceivedMediaBounds`, hostile-input audit B4) through the real
/// request coordinator against tuwunel: the composition's meter over the coordinator's board, the coordinator's own
/// partial file beside the destination, and the cache's clean-up of it.
@Suite(.scratchDirectory)
struct ReceivedMediaBoundsIntegrationTests {
    /// tuwunel serves 6 MiB for a file whose message declares 500,000 bytes: the person's open fails as larger than
    /// declared, and the cache folder holds nothing of it, neither the file nor a partial download.
    @Test func aFileFarOverItsDeclaredSizeFailsAndLeavesNothingInTheCache() async throws {
        try await MediaFixture.with { media in
            // Arrange
            let uri = try await media.upload(Data(count: 6 << 20), contentType: "application/octet-stream")
            let declared = try ByteCount(500_000)
            let request = MediaRequest(
                key: try MediaResourceKey(source: .plain(uri), variant: .original), role: .content, target: .file, priority: .userInitiated,
                demand: .userAction(declared: .valid(declared)))

            // Act
            let subscription = await media.repository.subscribe(request, for: MediaConsumer())
            _ = await media.firstState(of: subscription) { if case .failed(.awaitingUserAction, _) = $0 { true } else { false } }
            await media.repository.requestDownload(request.key)
            let state = await media.firstState(of: subscription) { state in
                if case .failed(.awaitingUserAction, _) = state {
                    return false
                }
                return mediaIsReady(state) || mediaFailed(state)
            }
            await media.repository.release(subscription)
            let folder = media.cache.directory.path(percentEncoded: false)
            let left = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0 != "tmp" }

            // Assert
            #expect(state == .failed(.largerThanAllowed(.declared(declared, allowed: 565_536)), .onUserAction))
            #expect(left == [])
        }
    }
}
