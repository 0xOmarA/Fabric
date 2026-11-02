import FabricAPI
import FabricCore
import FabricE2EE
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// A history bundle's media after the logout journal's wipe retired the account directory (EI 1.11, 1.36; backbone
/// 3.1; CR-W13-71): the download's staging folder is an `AccountFolder`, so the bundle fails before any request and
/// neither `accounts/<key>/` nor its `staging/` comes back.
@Suite(.scratchDirectory)
struct BundleMediaStagingTests {
    /// The owner downloads a bundle for an account whose directory the wipe moved to its tombstone: the bytes are never
    /// asked for, the media fails as a local fault, and the account directory stays absent.
    @Test func bundleOfARetiredAccountDirectoryDownloadsNothingAndCreatesNothing() async throws {
        // Arrange
        let root = FabricPaths(root: try TestScratch.newFolder(named: "bundle"))
        let key = try AccountKey("0123456789abcdef0123456789abcdef")
        let paths = root.account(key)
        try FileManager.default.createDirectory(at: paths.spill, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: paths.directory, to: root.accounts.appending(path: ".wipe-" + key.rawValue, directoryHint: .isDirectory))
        let transfers = CountingTransfers()
        let media = LocatorBundleMedia(transfers: transfers, scope: .account(key), staging: paths.stagingFolder) { .unknown }
        let uri = try MxcUri("mxc://example.org/bundle")

        // Act
        var failure: NetworkFailure?
        do throws(NetworkFailure) {
            _ = try await media.ciphertext(of: uri, trace: TraceID.random())
        } catch {
            failure = error
        }

        // Assert
        #expect(failure == .localFault(.unclassifiedTransportOutcome))
        #expect(transfers.calls == 0)
        #expect(!FileManager.default.fileExists(atPath: paths.directory.path(percentEncoded: false)))
    }
}

/// Transfers that count their calls and fail every one as cancelled.
private final class CountingTransfers: TransferSender {
    /// The calls so far.
    private let count = Mutex(0)

    /// The calls so far.
    var calls: Int {
        count.withLock { $0 }
    }

    /// Counts the call and fails.
    func upload(_ request: UploadRequest, progress: TransferID) async throws(NetworkFailure) -> UploadReceipt {
        count.withLock { $0 += 1 }
        throw .cancelled
    }

    /// Counts the call and fails.
    func download(_ request: DownloadRequest, into target: DownloadTarget, progress: TransferID) async throws(NetworkFailure) -> DownloadReceipt {
        count.withLock { $0 += 1 }
        throw .cancelled
    }
}
