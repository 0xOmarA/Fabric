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

    /// What a bundle download leaves on disk (A4): a file an earlier process left in `staging/` when a crash cut its
    /// download short is gone once the next download starts, the download's own file is gone when it returns its bytes,
    /// and one whose transfer failed after writing leaves no file either. Nothing of the sweep of staged media's own
    /// files is touched.
    @Test func aBundleDownloadLeavesNoFileAndRemovesOneACrashLeft() async throws {
        // Arrange
        let root = FabricPaths(root: try TestScratch.newFolder(named: "bundle-leftover"))
        let key = try AccountKey("0123456789abcdef0123456789abcdef")
        let paths = root.account(key)
        try FileManager.default.createDirectory(at: paths.staging, withIntermediateDirectories: true)
        let leftover = paths.staging.appending(path: "bundle-0F1E2D3C-crashed", directoryHint: .notDirectory)
        let staged = paths.staging.appending(path: String(repeating: "a", count: 32), directoryHint: .notDirectory)
        try Data([1, 2, 3]).write(to: leftover)
        try Data([4, 5, 6]).write(to: staged)
        let uri = try MxcUri("mxc://example.org/bundle")
        let writing = WritingTransfers(bytes: [9, 8, 7], failAfterWriting: false)
        let failing = WritingTransfers(bytes: [9, 8, 7], failAfterWriting: true)

        // Act
        let bytes = try await LocatorBundleMedia(transfers: writing, scope: .account(key), staging: paths.stagingFolder) { .unknown }
            .ciphertext(of: uri, trace: TraceID.random())
        let afterDownload = try Self.bundleFiles(in: paths.staging)
        var failure: NetworkFailure?
        do throws(NetworkFailure) {
            _ = try await LocatorBundleMedia(transfers: failing, scope: .account(key), staging: paths.stagingFolder) { .unknown }
                .ciphertext(of: uri, trace: TraceID.random())
        } catch {
            failure = error
        }

        // Assert
        #expect(bytes == [9, 8, 7])
        #expect(afterDownload.isEmpty, "\(afterDownload)")
        #expect(failure == .cancelled)
        #expect(try Self.bundleFiles(in: paths.staging).isEmpty)
        #expect(writing.wrote.count == 1 && failing.wrote.count == 1)
        #expect(FileManager.default.fileExists(atPath: staged.path(percentEncoded: false)))
    }

    /// The bundle files in `folder`.
    static func bundleFiles(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).filter { $0.hasPrefix("bundle-") }.sorted()
    }
}

/// Transfers that write `bytes` to the download's destination, then answer it or, with `failAfterWriting`, fail as a
/// transfer cut short does; they record where they wrote.
private final class WritingTransfers: TransferSender {
    /// The bytes written.
    private let bytes: [UInt8]
    /// Whether the download fails after its bytes are written.
    private let failAfterWriting: Bool
    /// The files written.
    private let written = Mutex<[URL]>([])

    /// Transfers writing `bytes`.
    init(bytes: [UInt8], failAfterWriting: Bool) {
        self.bytes = bytes
        self.failAfterWriting = failAfterWriting
    }

    /// The files written.
    var wrote: [URL] {
        written.withLock { $0 }
    }

    /// Never called.
    func upload(_ request: UploadRequest, progress: TransferID) async throws(NetworkFailure) -> UploadReceipt {
        throw .cancelled
    }

    /// Writes the bytes to the destination.
    func download(_ request: DownloadRequest, into target: DownloadTarget, progress: TransferID) async throws(NetworkFailure) -> DownloadReceipt {
        do {
            try Data(bytes).write(to: target.destination)
        } catch {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        written.withLock { $0.append(target.destination) }
        if failAfterWriting {
            throw .cancelled
        }
        return DownloadReceipt(file: target.destination, byteCount: UInt64(bytes.count), contentType: nil, serverDate: .unknown(.notReportedByServer))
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
