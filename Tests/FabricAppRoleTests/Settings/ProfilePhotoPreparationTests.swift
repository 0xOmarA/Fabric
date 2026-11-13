@testable import FabricAppRole
import FabricAccount
import FabricCore
import FabricMedia
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The profile photo's preparation (DESIGN 3.24.2, R163): the decode, the crop, the scaling, the JPEG encodes and the
/// staging write of `ProfileSettings.setPhoto` run on the concurrent pool, never on the main actor, whatever actor asks.
@MainActor
@Suite(.scratchDirectory)
struct ProfilePhotoPreparationTests {
    /// A 1 by 1 PNG.
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    /// Asked from the main actor, the picture is rendered and staged away from the main thread, and the staged file holds
    /// a JPEG.
    @Test func photoIsPreparedAwayFromTheMainActor() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "photo")
        let picture = folder.appending(path: "picked.png")
        try Self.png.write(to: picture)
        let staging = ProfilePhotoStaging(staging: AccountFolder(["staging"], in: folder))
        let threads = Mutex<[Bool]>([])

        // Act
        let prepared = await ProfileSettings.prepare(picture, crop: .whole, limit: nil, staging: staging, name: "intent") {
            threads.withLock { $0.append(Thread.isMainThread) }
        }

        // Assert
        guard case .staged(let photo) = prepared else {
            Issue.record("the photo was not staged: \(prepared)")
            return
        }
        #expect(threads.withLock { $0 } == [false])
        #expect(photo.contentType == "image/jpeg")
        #expect(staging.names() == ["intent"])
    }
}
