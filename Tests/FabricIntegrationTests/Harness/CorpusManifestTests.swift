import FabricCore
import FabricTestHarness
import Testing

/// `CorpusManifest`, what a design corpus build seeded: the parts it made, each once, the expectations of each row and
/// the window states each render-time row selected, in the order they were recorded.
struct CorpusManifestTests {
    /// Parts made twice are recorded once; a row's expectations and selections keep the order they came in, and a row
    /// with none has none.
    @Test func manifestRecordsEachPartOnceAndEveryExpectationAndSelectionInOrder() throws {
        // Arrange
        var manifest = CorpusManifest()
        let room = try RoomId("!alice:example.org")

        // Act
        manifest.made(.cast)
        manifest.made(.castPhotos)
        manifest.made(.cast)
        manifest.expect(.direct(room), for: .aliceDirect)
        manifest.expect(.encrypted(room), for: .aliceDirect)
        manifest.select(.aliasNotFound, for: .cast)
        manifest.select(.joinRefused, for: .cast)

        // Assert
        #expect(manifest.parts == [.cast, .castPhotos])
        #expect(manifest.expectations[.aliceDirect] == [.direct(room), .encrypted(room)])
        #expect(manifest.expectations[.cast] == nil)
        #expect(manifest.selections[.cast] == [.aliasNotFound, .joinRefused])
    }
}
