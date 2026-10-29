import FabricAPI
import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import Testing

/// The upload limit every account's send reads is the stored facts' `m.upload.size` (R031; `authed-content-repo.yaml`
/// getConfigAuthed): stated bytes are the limit, and facts never recorded, a media configuration not known or stating
/// no size leave it unknown, so the server's 413 decides.
struct StoredUploadLimitTests {
    /// The facts of a refresh that recorded `mediaConfig`.
    private static func recorded(_ mediaConfig: Knowledge<MediaConfig>) throws -> StoredServerFacts {
        .recorded(
            ServerFacts(
                versions: .unknown(.notYetLoaded), capabilities: .unknown(.notYetLoaded), mediaConfig: mediaConfig,
                authMetadata: .unknown(.notYetLoaded), refreshedAt: try CommitSeq(3)))
    }

    /// Only a stated size is a limit.
    @Test func onlyAStatedUploadSizeIsALimit() throws {
        // Arrange
        let cases: [StoredServerFacts] = [
            try Self.recorded(.known(MediaConfig(uploadSize: 1_000))), try Self.recorded(.known(MediaConfig())), try Self.recorded(.confirmedAbsent),
            try Self.recorded(.unknown(.notYetLoaded)), .neverRecorded,
        ]

        // Act
        let limits = cases.map(StoredUploadLimit.limit(of:))

        // Assert
        #expect(limits == [.bytes(1_000), .unknown, .unknown, .unknown, .unknown])
    }
}
