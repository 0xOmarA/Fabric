import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The inbox's step from version 1 to 2 (`InboxStamp`, U-A-1): the version 1 fixture, opened by this build, keeps its row,
/// unstamped, which the importer reads as written by an older build and holds; the version 2 fixture reads its stamp back.
@Suite(.serialized, .scratchDirectory)
struct InboxStampMigrationTests {
    /// The version 1 fixture's command is kept, with no stamp.
    @Test func theVersionOneInboxKeepsItsRowUnstamped() async throws {
        // Act
        let lines = try await FixtureMigrationTests.openInboxFixture(.first)

        // Assert
        #expect(lines == FixtureSamples.expectedInboxFromVersionOne)
    }
}
