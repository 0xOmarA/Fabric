import FabricAPI
import FabricCore
import FabricMedia
import FabricProtocol
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The media cache's launch sweep (ES 1.5.3) runs after the first frame, exactly when the timeline starts loading its
/// pictures, so it meets this process's own writes: it never touches a file a download or an import of this process is
/// writing, whatever its size or age, and trims only the rest. Each test holds one such write open at the moment the
/// sweep runs: a download continuing an old partial file, a download whose file reached its final name but is not
/// indexed yet, an import written into `tmp/` but not moved into place yet.
@Suite(.scratchDirectory)
struct MediaSweepTests {
    /// A download is continuing the largest and oldest partial file in the cache (600 MiB) while 1.2 GiB of partial
    /// downloads nobody runs lie beside it (sparse files, which take no disk): the sweep leaves the running one as it
    /// was, deletes the stale ones oldest first until they fit in 1 GiB, and the download then finishes into the cache
    /// with every byte. Whatever order a sweep deleted in, the running file would go first if it counted.
    @Test func theSweepKeepsARunningDownloadsPartialAndTrimsStaleOnesOldestFirst() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let key = try MediaResourceKey(source: .plain(try RepositoryHarness.uri("running")), variant: .original)
            let gate = FakeGate()
            harness.transfers.answer(RepositoryHarness.downloadPath("running"), with: .resuming(gate))
            try await harness.cache.prepareDirectory()
            let received: Int64 = 600 << 20
            let rest = Data("the last bytes of the original".utf8)
            let running = Self.partial(of: key.digest, in: harness.cache)
            try Self.plantSparse(running, bytes: received, daysAgo: 30)
            var stale: [URL] = []
            for (index, (mebibytes, days)) in [(300, 20), (450, 10), (480, 5)].enumerated() {
                let other = try MediaResourceKey(source: .plain(try RepositoryHarness.uri("stale\(index)")), variant: .original)
                let url = Self.partial(of: other.digest, in: harness.cache)
                try Self.plantSparse(url, bytes: Int64(mebibytes) << 20, daysAgo: days)
                stale.append(url)
            }
            // The message declares the original's size, as a download this large is bounded by it (`ReceivedMediaBounds`).
            let declared = try ByteCount(received + Int64(rest.count))
            let request = MediaRequest(
                key: key, role: .content, target: .file, priority: .visible, demand: .automaticUpTo(declared, declared: .valid(declared)))
            let subscription = await harness.repository.subscribe(request, for: MediaConsumer())
            await harness.time.settle()
            let downloading = harness.transfers.requests.count

            // Act
            let report = try await harness.repository.sweepAfterLaunch()
            let runningAfterSweep = Self.size(of: running)
            let staleLeft = stale.map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
            gate.open(with: rest)
            await harness.time.settle()
            let cached = try await harness.cache.lookup(key.digest)
            let tail = try cached.map { file in
                let handle = try FileHandle(forReadingFrom: file.url)
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64(received))
                return try handle.readToEnd()
            }
            await harness.repository.release(subscription)

            // Assert
            #expect(downloading == 1)
            #expect(runningAfterSweep == received)
            #expect(staleLeft == [false, true, true])
            #expect(report.partialFiles == 1)
            #expect(cached?.bytes == received + Int64(rest.count))
            #expect(tail == rest)
        }
    }

    /// A download's file reached its final name and waits there to be indexed (an attachment's hash check) when the sweep
    /// runs: the sweep does not take it for a file a kill left without a row, and the download finishes into the cache.
    @Test func aDownloadInstalledButNotYetIndexedIsNotSwept() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let key = try MediaResourceKey(source: .plain(try RepositoryHarness.uri("installed")), variant: .original)
            let gate = FakeGate()
            let sent = Data("a picture the timeline asked for".utf8)
            harness.transfers.answer(RepositoryHarness.downloadPath("installed"), with: .installedThenHeld(sent, gate))
            let request = MediaRequest(key: key, role: .content, target: .file, priority: .visible, demand: .automatic)
            let subscription = await harness.repository.subscribe(request, for: MediaConsumer())
            await harness.time.settle()
            let installed = FileManager.default.fileExists(atPath: harness.cache.file(for: key.digest).path(percentEncoded: false))

            // Act
            let report = try await harness.repository.sweepAfterLaunch()
            gate.open(with: Data())
            await harness.time.settle()
            let cached = try await harness.cache.lookup(key.digest)
            let bytes = cached.flatMap { try? Data(contentsOf: $0.url) }
            await harness.repository.release(subscription)

            // Assert
            #expect(installed)
            #expect(report.orphanFiles == 0)
            #expect(bytes == sent)
        }
    }

    /// An import of Fabric's own upload is written into `tmp/` and not moved into place yet when the sweep runs, beside a
    /// file a killed import left there: the sweep deletes the left one only, and the import then lands in the cache.
    @Test func anImportBeingWrittenIsNotSweptAndALeftOneIs() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let cache = DiskMediaCache(directory: scratch.appending(path: "media"))
        let key = try MediaResourceKey(source: .plain(try RepositoryHarness.uri("imported")), variant: .original)
        let killed = try MediaResourceKey(source: .plain(try RepositoryHarness.uri("killed")), variant: .original)
        try await cache.claim(key.digest)
        try cache.importFolder.create(.standard)
        let target = cache.importTarget(for: key.digest)
        let written = Data("the picture Fabric uploaded".utf8)
        try written.write(to: target)
        let left = cache.importTarget(for: killed.digest)
        try Data("what a killed import wrote".utf8).write(to: left)

        // Act
        let report = try await cache.sweep()
        let leftAfterSweep = FileManager.default.fileExists(atPath: left.path(percentEncoded: false))
        let imported = try? await cache.importFile(target, as: key.digest, pool: .originals, content: .plainBytes)
        let bytes = imported.flatMap { try? Data(contentsOf: $0.url) }

        // Assert
        #expect(report.importFiles == 1)
        #expect(!leftAfterSweep)
        #expect(bytes == written)
    }

    /// The partial download file of `digest` in `cache`, where the transfer coordinator writes it.
    static func partial(of digest: MediaKeyDigest, in cache: DiskMediaCache) -> URL {
        cache.directory.appending(path: ".\(digest.hex).download", directoryHint: .notDirectory)
    }

    /// Makes `url` a sparse file of `bytes` last written `daysAgo` days ago.
    static func plantSparse(_ url: URL, bytes: Int64, daysAgo: Int) throws {
        FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(bytes))
        try handle.close()
        try date(url, daysAgo: daysAgo)
    }

    /// The size of the file at `url`, `nil` when there is none.
    static func size(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)))
            .flatMap { $0[.size] as? NSNumber }
            .map(\.int64Value)
    }

    /// The day the planted files' ages count back from: a fixed date, since only their order matters.
    static let today = Date(timeIntervalSince1970: 1_763_000_000)

    /// Sets `url`'s modification date to `daysAgo` days before `today`.
    static func date(_ url: URL, daysAgo: Int) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: today.addingTimeInterval(-Double(daysAgo) * 86_400)], ofItemAtPath: url.path(percentEncoded: false))
    }
}
