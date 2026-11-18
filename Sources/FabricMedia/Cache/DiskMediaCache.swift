package import FabricAPI
package import FabricCore
package import Foundation
internal import os

/// The media disk cache of one account (ES 1.5.3): `~/Library/Caches/Fabric/<AccountKey>/media/`, one file
/// per resource named by the hex SHA-256 of its key, indexed by `media-index.sqlite` beside the folder.
///
/// The cache makes its folder and the import folder inside it one level at a time and never the account's cache
/// directory `<AccountKey>/` itself, which the owner makes at acquisition (backbone 3.1). Once the logout wipe moved
/// that directory away, every write fails as `io` and makes nothing, so a cache still open in a window cannot leave a
/// logged-out account's media or index on disk.
///
/// Files hold the bytes exactly as served: ciphertext for encrypted attachments, so encrypted media is never
/// at rest in plaintext here (ES 1.5.6). A file becomes visible only once its row exists; a kill between
/// installing a file and indexing it leaves a file without a row, which the launch sweep deletes, and a row
/// whose file vanished is deleted when looked up, so a kill at any point leaves a consistent cache. Access
/// order is batched in memory and written by `flushAccesses` (every 30 s, by the repository's loop).
/// Eviction of re-downloadable bytes is not a destructive action (backbone 5.4); clearing the whole cache is,
/// and takes the user's `DestructiveConsent`.
///
/// ```swift
/// let cache = DiskMediaCache(directory: paths.account(key).mediaCache)
/// if let hit = await cache.lookup(key.digest) { ... }
/// ```
package actor DiskMediaCache {
    /// The folder of the cache files.
    package nonisolated let directory: URL
    /// The folder of the cache files as the cache creates it: inside the account's cache directory, never with it.
    private nonisolated let folder: AccountFolder
    /// `tmp/` inside the cache folder, where an import is written before it is moved into place.
    package nonisolated let importFolder: AccountFolder
    /// The index file beside the folder.
    package nonisolated let indexURL: URL
    /// Pool budgets.
    private let budgets: CacheBudgets
    /// The index, once opened.
    private var index: IndexState = .closed
    /// Access sequence numbers not written yet.
    private var pendingAccesses: [MediaKeyDigest: Int64] = [:]
    /// The indexed files this cache counts in the census (`cache.media.entries`, backbone 6.4): the index's rows once it
    /// opened, followed after every change, and none once the cache is gone.
    private let entries: LiveCounter
    /// The rows last counted into `entries`.
    private var countedEntries = 0
    /// Reads the rows `entries` counts: the index's `count(*)`, which a test replaces with a read that fails.
    private let readEntryCount: @Sendable (MediaIndex) throws(MediaStorageFailure) -> Int
    /// Lists the cache's folder for the launch sweep: the file system, or a test's counting stand-in. The sweep lists
    /// this cache's own folder and nothing else.
    private let listing: DirectoryListing
    /// The resources this process is writing (`claim(_:)`): a download running or resumable, an import being written.
    /// The launch sweep never touches their files.
    private var claimed: Set<MediaKeyDigest> = []

    /// The largest total of partial downloads the launch sweep keeps (resumable bytes, ES 1.3.8).
    package static let partialDownloadAllowance: Int64 = 1 << 30
    /// Rows deleted per eviction transaction.
    static let evictionBatch = 200

    /// The cache in `directory`, with its index at `directory`'s sibling `media-index.sqlite`. `directory`'s parent is the
    /// account's cache directory, which the cache never makes.
    package init(directory: URL, budgets: CacheBudgets = CacheBudgets(), census: ResourceCensus = .standalone(), listing: DirectoryListing = .system) {
        self.init(directory: directory, budgets: budgets, census: census, listing: listing) { (index: MediaIndex) throws(MediaStorageFailure) -> Int in
            try index.entryCount()
        }
    }

    /// The cache in `directory`, reading the rows it counts in `census` through `readEntryCount`, listing its folder
    /// through `listing`.
    init(
        directory: URL, budgets: CacheBudgets, census: ResourceCensus, listing: DirectoryListing = .system,
        readEntryCount: @escaping @Sendable (MediaIndex) throws(MediaStorageFailure) -> Int
    ) {
        self.directory = directory
        self.listing = listing
        folder = AccountFolder([directory.lastPathComponent], in: directory.deletingLastPathComponent())
        importFolder = folder.appending("tmp")
        indexURL = directory.deletingLastPathComponent().appending(path: "media-index.sqlite", directoryHint: .notDirectory)
        self.budgets = budgets
        entries = census.counter(CensusName("cache.media.entries"))
        self.readEntryCount = readEntryCount
    }

    /// The cache is gone: its rows are no longer this process's to count.
    deinit {
        entries.moved(from: countedEntries, to: 0)
    }

    /// The file a resource's bytes are installed at; the download's partial file lives beside it.
    package nonisolated func file(for key: MediaKeyDigest) -> URL {
        directory.appending(path: key.hex, directoryHint: .notDirectory)
    }

    /// The cached file of `key`, marked as just used, or `nil` when it is not cached. A row whose file is gone, or
    /// whose file no longer has the size the row recorded (a download installed without a flush loses its bytes in a
    /// power cut, leaving an empty or short file), is deleted with its file, so the media is fetched again instead of
    /// failing to decode, or failing its hash, on every try.
    package func lookup(_ key: MediaKeyDigest) throws(MediaStorageFailure) -> CachedFile? {
        let opened = try openIndex()
        guard let entry = try opened.entry(key) else {
            return nil
        }
        let url = file(for: key)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? NSNumber)?.int64Value
        guard size == entry.bytes else {
            try opened.delete([key])
            countEntries(opened)
            if size != nil {
                Log.media.error("a cached media file had lost bytes and is fetched again")
                try? FileManager.default.removeItem(at: url)
            }
            return nil
        }
        pendingAccesses[key] = opened.takeSequence()
        return CachedFile(url: url, bytes: entry.bytes, content: entry.content)
    }

    /// Where an import of `key` is written before `importFile` moves it into place: `tmp/<hex>.<random>`, so the
    /// launch sweep can tell whose it is.
    package nonisolated func importTarget(for key: MediaKeyDigest) -> URL {
        importFolder.url.appending(path: "\(key.hex).\(RandomName.make())", directoryHint: .notDirectory)
    }

    /// Claims `key` for a write of this process and creates the cache folder: from now until its bytes are indexed,
    /// the launch sweep leaves its file, its partial download and its import files alone, whatever their size or age.
    /// A download claims before its request goes out and an import before it writes its file, so nothing either writes
    /// exists unclaimed; the claim and the sweep both run on this actor, so a sweep sees a write either claimed or not
    /// yet begun. A write that fails or is cancelled keeps its claim for the life of the process, because this process
    /// may resume it; what it left is the next launch's sweep's.
    package func claim(_ key: MediaKeyDigest) throws(MediaStorageFailure) {
        claimed.insert(key)
        try Self.makeFolder(folder)
    }

    /// Indexes the file installed at `file(for: key)` in `pool`, then evicts the pool down to 80% of its
    /// budget when it is over. A failed index write deletes the file, so no file exists without its row
    /// for longer than the call. Ends `key`'s claim: its bytes are indexed, or gone.
    package func commit(_ key: MediaKeyDigest, pool: CachePool, content: CachedContent) throws(MediaStorageFailure) -> CachedFile {
        defer { claimed.remove(key) }
        let url = file(for: key)
        guard let size = Self.size(of: url) else {
            throw .io
        }
        do {
            let opened = try openIndex()
            try opened.insert(IndexedEntry(key: key, pool: pool, bytes: size, content: content))
            pendingAccesses[key] = nil
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        try evict(pool, keeping: key)
        countEntries(try openIndex())
        return CachedFile(url: url, bytes: size, content: content)
    }

    /// Moves `source` into the cache as `key`'s file and indexes it (imports of Fabric's own uploads,
    /// ES 1.5.7). The source is consumed.
    package func importFile(_ source: URL, as key: MediaKeyDigest, pool: CachePool, content: CachedContent)
        throws(MediaStorageFailure) -> CachedFile
    {
        do throws(MediaStorageFailure) {
            try Self.makeFolder(folder)
        } catch {
            try? FileManager.default.removeItem(at: source)
            throw error
        }
        do {
            _ = try FileManager.default.replaceItemAt(file(for: key), withItemAt: source)
        } catch {
            try? FileManager.default.removeItem(at: source)
            throw MediaStorageFailure(fileError: error)
        }
        return try commit(key, pool: pool, content: content)
    }

    /// Creates the cache folder if needed, so a download can write its partial file beside its destination.
    package func prepareDirectory() throws(MediaStorageFailure) {
        try Self.makeFolder(folder)
    }

    /// Deletes `key`'s file and row (a redaction, a corrupted file).
    package func remove(_ key: MediaKeyDigest) throws(MediaStorageFailure) {
        let opened = try openIndex()
        try opened.delete([key])
        countEntries(opened)
        pendingAccesses[key] = nil
        try? FileManager.default.removeItem(at: file(for: key))
    }

    /// Deletes what a download of `key` left that is not indexed: its file, its partial file and the partial's resume
    /// record (`.<hex>.download`, `.<hex>.download-resume`), so a download cut past its bound (`ReceivedMediaBounds`)
    /// leaves nothing to resume or to sweep. The claim stays, as a failed download's does.
    package func discardDownload(of key: MediaKeyDigest) {
        let url = file(for: key)
        let partial = directory.appending(path: ".\(key.hex).download", directoryHint: .notDirectory)
        for leftover in [url, partial, directory.appending(path: ".\(key.hex).download-resume", directoryHint: .notDirectory)] {
            try? FileManager.default.removeItem(at: leftover)
        }
    }

    /// Writes the batched access order.
    package func flushAccesses() throws(MediaStorageFailure) {
        guard !pendingAccesses.isEmpty else {
            return
        }
        try openIndex().recordAccesses(pendingAccesses)
        pendingAccesses = [:]
    }

    /// The bytes indexed in `pool`.
    package func bytes(in pool: CachePool) throws(MediaStorageFailure) -> Int64 {
        try openIndex().bytes(in: pool)
    }

    /// The launch sweep (after the first frame, off the main actor). It lists this cache's folder, and its `tmp/` when
    /// there is one, and touches only what this process is not writing (`claim(_:)`):
    /// - a cache file without a row (a kill between installing a file and indexing it) and a row without a file;
    /// - an import file in `tmp/` (a kill while importing);
    /// - partial downloads whose size cannot be read, then the oldest until the rest fit in `partialDownloadAllowance`.
    /// A claimed resource's file, partial download and import files are never touched and do not count against the
    /// allowance. Names the cache never writes are left alone. One call runs without suspending, so no claim or write
    /// of this actor interleaves with it.
    package func sweep() throws(MediaStorageFailure) -> SweepReport {
        let opened = try openIndex()
        let indexed = try opened.allKeys()
        let indexedNames = Set(indexed.map(\.hex))
        let claimedNames = Set(claimed.map(\.hex))
        var files: Set<String> = []
        var partials: [String] = []
        var hasImports = false
        for name in listing.names(directory) {
            switch CacheEntry(name) {
            case .file(let hex): files.insert(hex)
            case .partial(let hex) where !claimedNames.contains(hex): partials.append(name)
            case .partial: continue
            case .importFolder: hasImports = true
            case .other: continue
            }
        }
        let orphanFiles = files.subtracting(indexedNames).subtracting(claimedNames)
        orphanFiles.forEach { try? FileManager.default.removeItem(at: directory.appending(path: $0, directoryHint: .notDirectory)) }
        let missing = indexed.filter { !files.contains($0.hex) }
        try opened.delete(Array(missing))
        countEntries(opened)
        let removedImports = hasImports ? sweepImports(keeping: claimedNames) : 0
        let removedPartials = trimPartials(partials)
        return SweepReport(orphanFiles: orphanFiles.count, orphanRows: missing.count, partialFiles: removedPartials, importFiles: removedImports)
    }

    /// Deletes the files in `tmp/` that no claimed import owns: what a kill during an import left. How many it deleted.
    private func sweepImports(keeping claimedNames: Set<String>) -> Int {
        let folder = importFolder.url
        let left = listing.names(folder).filter { name in
            !claimedNames.contains(String(name.prefix { $0 != "." }))
        }
        left.forEach { try? FileManager.default.removeItem(at: folder.appending(path: $0, directoryHint: .notDirectory)) }
        return left.count
    }

    /// Deletes every cached file and row: "Clear media cache" in Settings, which only the confirmation that
    /// constructs `DestructiveConsent` can reach (backbone 5.4, ES 1.5.3). Files that could not be deleted fail it,
    /// though the rows are gone: the launch sweep deletes those files as orphans.
    package func clear(_ consent: DestructiveConsent) throws(MediaStorageFailure) {
        let opened = try openIndex()
        try opened.deleteAll()
        countEntries(opened)
        pendingAccesses = [:]
        do {
            try FileManager.default.removeItem(at: directory)
        } catch where FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) {
            throw MediaStorageFailure(fileError: error)
        } catch {
            return
        }
    }

    /// Evicts least recently used rows of `pool` (never `kept`) until it is at 80% of its budget, 200 rows
    /// per transaction.
    private func evict(_ pool: CachePool, keeping kept: MediaKeyDigest) throws(MediaStorageFailure) {
        let opened = try openIndex()
        var total = try opened.bytes(in: pool)
        guard total > budgets.budget(of: pool) else {
            return
        }
        try flushAccesses()
        let target = budgets.evictionTarget(of: pool)
        while total > target {
            let candidates = try opened.leastRecentlyUsed(in: pool, limit: Self.evictionBatch).filter { $0.key != kept }
            guard !candidates.isEmpty else {
                return
            }
            var running = total
            let victims = candidates.prefix { entry in
                guard running > target else {
                    return false
                }
                running -= entry.bytes
                return true
            }
            try opened.delete(victims.map(\.key))
            victims.forEach { try? FileManager.default.removeItem(at: file(for: $0.key)) }
            total = running
        }
    }

    /// Deletes the partial downloads `names` (and their records) whose size cannot be read, then the oldest until the
    /// rest fit in the allowance; returns how many files it deleted. `names` holds no claimed resource's partial.
    ///
    /// A partial download whose size cannot be read cannot be resumed reliably and would not count against
    /// the allowance, so it is always deleted rather than counted as empty and kept. Oldest first, by the time its
    /// last byte was written: the bytes least likely to be resumed go first.
    private func trimPartials(_ names: [String]) -> Int {
        let partials = names.map { name in
            let url = directory.appending(path: name, directoryHint: .notDirectory)
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
            return PartialFile(
                name: name, size: (attributes?[.size] as? NSNumber).map { PartialSize.measured($0.int64Value) } ?? .unreadable,
                written: attributes?[.modificationDate] as? Date ?? .distantPast)
        }
        var total = partials.reduce(Int64(0)) { total, partial in
            switch partial.size {
            case .measured(let bytes): total + bytes
            case .unreadable: total
            }
        }
        let excess = partials.sorted(by: PartialFile.deletedBefore).prefix { partial in
            switch partial.size {
            case .unreadable:
                return true
            case .measured(let bytes):
                guard total > Self.partialDownloadAllowance else {
                    return false
                }
                total -= bytes
                return true
            }
        }
        excess.forEach { partial in
            try? FileManager.default.removeItem(at: directory.appending(path: partial.name, directoryHint: .notDirectory))
            try? FileManager.default.removeItem(at: directory.appending(path: partial.name + "-resume", directoryHint: .notDirectory))
        }
        return excess.count
    }

    /// The index, opened on first use; a failed open is retried on the next call.
    private func openIndex() throws(MediaStorageFailure) -> MediaIndex {
        if case .open(let opened) = index {
            return opened
        }
        try Self.makeFolder(folder)
        let opened = try MediaIndex(url: indexURL)
        index = .open(opened)
        countEntries(opened)
        return opened
    }

    /// Moves the census count to the rows `opened` holds now. Counting never changes what the operation it follows did
    /// (CR-W13-70): a count that cannot be read leaves the census at the rows last counted, and the operation's own result
    /// stands.
    private func countEntries(_ opened: MediaIndex) {
        let rows: Int
        do {
            rows = try readEntryCount(opened)
        } catch {
            Log.media.error("indexed media files not counted: \(cases: error)")
            return
        }
        entries.moved(from: countedEntries, to: rows)
        countedEntries = rows
    }

    /// Creates `folder` inside the account's cache directory, classifying a failure as a storage failure: a full disk as
    /// `full`, and a cache directory the logout wipe moved away (or any other refusal) as `io`.
    private static func makeFolder(_ folder: AccountFolder) throws(MediaStorageFailure) {
        do {
            try folder.create(.standard)
        } catch {
            throw MediaStorageFailure(folderFailure: error)
        }
    }

    /// The size of a file, or `nil` when it does not exist.
    private static func size(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)))
            .flatMap { $0[.size] as? NSNumber }
            .map(\.int64Value)
    }
}

/// A cached file.
package struct CachedFile: Sendable, Equatable {
    /// Where it is.
    package let url: URL
    /// Its size.
    package let bytes: Int64
    /// Whether it holds plain bytes or ciphertext.
    package let content: CachedContent

    /// A cached file.
    package init(url: URL, bytes: Int64, content: CachedContent) {
        self.url = url
        self.bytes = bytes
        self.content = content
    }
}

/// What a launch sweep removed.
package struct SweepReport: Sendable, Equatable {
    /// Cache files that had no row.
    package let orphanFiles: Int
    /// Rows whose file was missing.
    package let orphanRows: Int
    /// Partial downloads beyond the allowance.
    package let partialFiles: Int
    /// Files in `tmp/` no import of this process was writing.
    package let importFiles: Int

    /// A report.
    package init(orphanFiles: Int, orphanRows: Int, partialFiles: Int, importFiles: Int = 0) {
        self.orphanFiles = orphanFiles
        self.orphanRows = orphanRows
        self.partialFiles = partialFiles
        self.importFiles = importFiles
    }
}

/// What a name in the cache folder is, as the launch sweep reads it.
private enum CacheEntry {
    /// A resource's file, `<hex>`.
    case file(String)
    /// A resource's partial download, `.<hex>.download`.
    case partial(String)
    /// `tmp/`, where imports are written.
    case importFolder
    /// Anything else: a partial download's resume record, a name the cache never writes.
    case other

    /// The entry named `name`.
    init(_ name: String) {
        if name == "tmp" {
            self = .importFolder
        } else if Self.isDigest(name) {
            self = .file(name)
        } else if name.hasPrefix("."), name.hasSuffix(".download"), case let hex = String(name.dropFirst().dropLast(".download".count)),
            Self.isDigest(hex)
        {
            self = .partial(hex)
        } else {
            self = .other
        }
    }

    /// Whether `name` is a digest's lower-case hexadecimal, as `MediaKeyDigest.hex` writes it.
    private static func isDigest(_ name: String) -> Bool {
        name.utf8.count == 64 && name.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }
}

/// Whether the index is open.
private enum IndexState {
    /// Not opened yet, or the last open failed.
    case closed
    /// Open.
    case open(MediaIndex)
}

/// A partial download in the cache folder.
private struct PartialFile {
    /// The file name.
    let name: String
    /// Its size, or that it could not be read.
    let size: PartialSize
    /// When its last byte was written; long ago when that cannot be read.
    let written: Date

    /// The sweep's deletion order: unreadable ones first, then the oldest.
    static func deletedBefore(_ first: PartialFile, _ second: PartialFile) -> Bool {
        switch (first.size, second.size) {
        case (.unreadable, .measured): true
        case (.measured, .unreadable): false
        default: first.written < second.written
        }
    }
}

/// The size of a partial download as the launch sweep sees it.
private enum PartialSize {
    /// The file's size in bytes.
    case measured(Int64)
    /// The file's attributes could not be read (it vanished or is inaccessible), so it cannot be resumed
    /// reliably.
    case unreadable
}

extension MediaStorageFailure {
    /// The class of a file-system error: no space left, or another failure (FabricAPI's one classification).
    init(fileError: any Error) {
        self.init(FileWriteFailure(fileError: fileError))
    }

    /// The media storage failure of a folder the cache could not make: `full` on a full disk, `io` when the account's
    /// cache directory is gone (the logout wipe moved it) or the creation was refused.
    init(folderFailure: AccountFolderFailure) {
        switch folderFailure {
        case .diskFull: self = .full
        case .accountDirectoryMissing, .refused: self = .io
        }
    }

    /// The media storage failure of a failed file write (the moved attachment sink's, CR-W12-60).
    package init(_ failure: FileWriteFailure) {
        switch failure {
        case .full: self = .full
        case .io: self = .io
        }
    }
}
