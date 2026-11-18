import FabricAPI
import FabricCore
import FabricCrypto
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// What a sent file leaves on disk (DC 12.5, 16): the staged ciphertext stays while a live send, a failed send waiting
/// for Try Again or the sent file's hold refers to it and goes once its send is done, cancelled or dismissed; the
/// plaintext an unencrypted room's upload reads never outlives its step. A kill of the store's writer at each commit of a
/// send (the store's own crash points, a `halt` in the harness's world) leaves what the next launch's pass deletes or
/// rightly keeps. Each test reads the staging folder and the temporary plaintext folder after every step.
@Suite(.scratchDirectory)
struct StagedMediaSweepTests {
    /// A sent file stays while its hold keeps it for the media repository, and goes at the first pass after the hold
    /// ended; the plaintext its upload read is gone once the send is done.
    @Test func sentFileStaysWhileHeldAndGoesOnceTheHoldEnds() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let file = try SendLimitFailureTests.stage(Data("a picture".utf8), into: harness.staging)
        let sweep = Self.sweep(harness)
        let intent = try await harness.submit(try SendLimitFailureTests.media(file))
        let queued = try await sweep.sweep(now: Self.moment)

        // Act
        let outcome = try await harness.settle(intent)
        let plaintextAfterSend = try Self.plaintextFiles(harness)
        let held = try await sweep.sweep(now: Self.moment)
        let holds = try await Self.holds(harness)
        try await Self.endHolds(in: harness)
        let ended = try await sweep.sweep(now: Self.moment)

        // Assert
        #expect(outcome == .succeeded)
        #expect(harness.server.uploads.first?.bytes == Array("a picture".utf8))
        #expect(queued.kept == [file.name])
        #expect(plaintextAfterSend.isEmpty)
        #expect(held.kept == [file.name])
        #expect(holds.count == 1)
        #expect(ended.released == [file.name])
        #expect(try Self.stagedNames(harness).isEmpty)
    }

    /// A send the server refused keeps its file for Try Again; dismissing it lets the next pass delete the file.
    @Test func failedSendKeepsItsFileUntilDismissed() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        harness.server.refuseUploads(with: .forbidden, status: 403)
        let file = try SendLimitFailureTests.stage(Data("refused".utf8), into: harness.staging)
        let sweep = Self.sweep(harness)
        let send = try SendLimitFailureTests.media(file)
        let intent = try await harness.submit(send)

        // Act
        let outcome = try await harness.settle(intent)
        let failed = try await sweep.sweep(now: Self.moment)
        let plaintextAfterFailure = try Self.plaintextFiles(harness)
        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: send.transaction))
        let dismissed = try await sweep.sweep(now: Self.moment)

        // Assert
        #expect(outcome.map { if case .failed = $0 { true } else { false } } == true)
        #expect(failed.kept == [file.name])
        #expect(plaintextAfterFailure.isEmpty)
        #expect(dismissed.released == [file.name])
        #expect(try Self.stagedNames(harness).isEmpty)
    }

    /// A queued send cancelled before it ran leaves nothing once the next pass ran.
    @Test func cancelledSendLeavesNothing() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let file = try SendLimitFailureTests.stage(Data("cancelled".utf8), into: harness.staging)
        let sweep = Self.sweep(harness)
        let send = try SendLimitFailureTests.media(file)
        try await harness.submit(send)
        let queued = try await sweep.sweep(now: Self.moment)

        // Act
        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: send.transaction))
        let cancelled = try await sweep.sweep(now: Self.moment)

        // Assert
        #expect(queued.kept == [file.name])
        #expect(cancelled.released == [file.name])
        #expect(try Self.stagedNames(harness).isEmpty)
        #expect(try Self.plaintextFiles(harness).isEmpty)
    }

    /// A quit while the message waits on the server (its file uploaded, the plaintext read and deleted) keeps the file
    /// for the next launch, whose pass keeps it, and the send then completes once, its hold keeping the file.
    @Test func quitInTheMiddleKeepsTheFileForTheNextLaunch() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        harness.server.hold()
        let file = try SendLimitFailureTests.stage(Data("interrupted".utf8), into: harness.staging)
        let intent = try await harness.submit(try SendLimitFailureTests.media(file))
        let run = try await harness.launch(watching: [intent])
        let held = await harness.server.awaitHeld(1, settling: harness.time)

        // Act
        await run.stop()
        let plaintextAfterQuit = try Self.plaintextFiles(harness)
        let relaunch = try await Self.sweep(harness).sweep(now: Self.moment)
        try await harness.settle()

        // Assert
        #expect(held == .reached)
        #expect(plaintextAfterQuit.isEmpty)
        #expect(relaunch.kept == [file.name])
        #expect(harness.server.puts.count == 1)
        #expect(try await Self.holds(harness).count == 1)
    }

    /// A kill between staging and the inbox commit leaves ciphertext whose key died with the process: the next launch
    /// keeps it while the send could still be on its way and deletes it once it is `unclaimedAge` old.
    @Test func killBeforeTheInboxCommitLeavesAFileDeletedOnceUnclaimedAge() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let file = try SendLimitFailureTests.stage(Data("never recorded".utf8), into: harness.staging)
        let rule = CrashScopeRule(name: "shared.inbox.beforeCommit", match: .occurrence(1), action: .halt)

        // Act
        let submitted = await CrashPoints.withRules([rule], world: harness.schema.rootURL) { _ in
            (try? await harness.submit(try SendLimitFailureTests.media(file))) != nil
        }
        let staged = Self.modified(file, in: harness)
        let atLaunch = try await Self.sweep(harness).sweep(now: staged)
        let anHourLater = try await Self.sweep(harness).sweep(now: staged.addingTimeInterval(3_600))

        // Assert
        #expect(!submitted)
        #expect(try await Self.intentCount(harness) == 0)
        #expect(atLaunch.waiting == [file.name])
        #expect(anHourLater.unclaimed == [file.name])
        #expect(try Self.stagedNames(harness).isEmpty)
    }

    /// A kill before the import's commit leaves the command in the inbox: the next launch keeps its file, however old,
    /// until the command is an intent.
    @Test func killBeforeTheImportCommitKeepsTheFileTheInboxNames() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let file = try SendLimitFailureTests.stage(Data("in the inbox".utf8), into: harness.staging)
        let rule = CrashScopeRule(name: "store.beforeCommit", match: .occurrence(1), action: .halt)

        // Act
        let imported = await CrashPoints.withRules([rule], world: harness.schema.rootURL) { _ in
            (try? await harness.submit(try SendLimitFailureTests.media(file))) != nil
        }
        let staged = Self.modified(file, in: harness)
        let atLaunch = try await Self.sweep(harness).sweep(now: staged.addingTimeInterval(86_400))
        _ = try await harness.importer.importPending()
        let afterImport = try await Self.sweep(harness).sweep(now: staged.addingTimeInterval(86_400))

        // Assert
        #expect(!imported)
        #expect(atLaunch.waiting == [file.name])
        #expect(afterImport.kept == [file.name])
    }

    /// A kill right after a cancel committed, before any pass ran: the next launch deletes the file at once, because a
    /// pass had seen it referred to.
    @Test func killAfterTheCancelCommitLeavesAFileTheNextLaunchDeletes() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let file = try SendLimitFailureTests.stage(Data("cancelled then killed".utf8), into: harness.staging)
        let send = try SendLimitFailureTests.media(file)
        try await harness.submit(send)
        _ = try await Self.sweep(harness).sweep(now: Self.moment)
        let rule = CrashScopeRule(name: "store.afterCommit", match: .occurrence(1), action: .halt)

        // Act
        _ = await CrashPoints.withRules([rule], world: harness.schema.rootURL) { _ in
            try? await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: send.transaction))
        }
        let atLaunch = try await Self.sweep(harness).sweep(now: Self.moment)

        // Assert
        #expect(try await Self.intentCount(harness) == 0)
        #expect(atLaunch.released == [file.name])
        #expect(try Self.stagedNames(harness).isEmpty)
    }

    /// The pass only judges what the staging writer makes: the spill folder, a history bundle's file and a name of
    /// another form stay, and a partial file goes once it is `unclaimedAge` old.
    @Test func passLeavesWhatTheStagingWriterDidNotMake() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let spill = harness.staging.appending(path: "spill", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: spill, withIntermediateDirectories: true)
        let partialName = ".\(String(repeating: "ab", count: 16)).partial"
        let others = ["history-bundle-1.bin", "bundle-2", "notes.txt", partialName]
        let old = Date(timeIntervalSince1970: 1_000_000)
        for name in others {
            let url = harness.staging.appending(path: name, directoryHint: .notDirectory)
            try Data("x".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path(percentEncoded: false))
        }

        // Act
        let report = try await Self.sweep(harness).sweep(now: Date(timeIntervalSince1970: 2_000_000))
        let left = try FileManager.default.contentsOfDirectory(atPath: harness.staging.path(percentEncoded: false)).sorted()

        // Assert
        #expect(report.unclaimed == [partialName])
        #expect(left == ["bundle-2", "history-bundle-1.bin", "notes.txt", "spill"])
    }

    /// The follower's first pass waits for the lease's first import pass, then a cancel's commit alone brings the
    /// next one, which deletes the file.
    @Test func followerPassesAfterTheFirstImportAndAfterEachOutgoingChange() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let file = try SendLimitFailureTests.stage(Data("followed".utf8), into: harness.staging)
        let send = try SendLimitFailureTests.media(file)
        _ = try await SendSubmitter(submitter: harness.submitter, submissions: harness.submissions).submit(send, origin: .ui)
        let imports = harness.importer.passEnds
        let sweep = Self.sweep(harness)
        let time = harness.time
        let generation = imports.generation
        let feed = harness.feed
        let follower = time.activity.root("test.stagedSweep") { await sweep.follow(feed: feed, firstImport: imports, since: generation, time: time.timeSource) }
        await time.settle()
        let beforeImport = Self.modified(file, in: harness)

        // Act
        _ = try await harness.importer.importPending()
        await time.settle()
        let afterImport = Self.modified(file, in: harness)
        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: send.transaction))
        await time.settle()
        let left = try Self.stagedNames(harness)
        follower.cancel()
        await follower.value

        // Assert
        #expect(beforeImport != StagedMediaSweep.releasedMark)
        #expect(afterImport == StagedMediaSweep.releasedMark)
        #expect(left.isEmpty)
    }

    /// An idle account whose staging folder holds nothing the sweep could later delete (a file a queued send refers to,
    /// a history bundle) leaves no timer after its passes: an idle owner wakes for nothing.
    @Test func followerLeavesNoTimerWhileNothingCanAge() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let file = try SendLimitFailureTests.stage(Data("queued".utf8), into: harness.staging)
        try await harness.submit(try SendLimitFailureTests.media(file))
        try Data("bundle".utf8).write(to: harness.staging.appending(path: "history-bundle-1.bin", directoryHint: .notDirectory))
        let time = harness.time
        let sweep = Self.sweep(harness)
        let feed = harness.feed
        let imports = harness.importer.passEnds

        // Act
        let follower = time.activity.root("test.stagedSweep") { await sweep.follow(feed: feed, firstImport: imports, since: 0, time: time.timeSource) }
        _ = try await harness.importer.importPending()
        await time.settle()
        let sleepers = time.sleeperCount
        let marked = Self.modified(file, in: harness)
        follower.cancel()
        await follower.value

        // Assert
        #expect(marked == StagedMediaSweep.releasedMark)
        #expect(sleepers == 0, "sleepers: \(time.sleepers)")
    }

    /// A file a killed process staged and never recorded keeps one timer, set to the moment it is an hour old: the pass
    /// then deletes it and no timer is left.
    @Test func followerSleepsUntilAnUnclaimedFileIsAnHourOldThenDeletesIt() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let time = harness.time
        let file = try SendLimitFailureTests.stage(Data("never recorded".utf8), into: harness.staging)
        let staged = Date(timeIntervalSince1970: Double(time.timeSource.mac.now().milliseconds) / 1_000)
        try FileManager.default.setAttributes([.modificationDate: staged], ofItemAtPath: file.url(in: harness.staging).path(percentEncoded: false))
        let sweep = Self.sweep(harness)
        let feed = harness.feed
        let imports = harness.importer.passEnds
        let follower = time.activity.root("test.stagedSweep") { await sweep.follow(feed: feed, firstImport: imports, since: 0, time: time.timeSource) }
        _ = try await harness.importer.importPending()
        await time.settle()
        let sleepersWhileYoung = time.sleeperCount

        // Act
        await time.advance(by: .seconds(3_599))
        let leftBeforeTheHour = try Self.stagedNames(harness)
        await time.advance(by: .seconds(1))
        let leftAfterTheHour = try Self.stagedNames(harness)
        let sleepersAfter = time.sleeperCount
        follower.cancel()
        await follower.value

        // Assert
        #expect(sleepersWhileYoung == 1)
        #expect(leftBeforeTheHour == [file.name])
        #expect(leftAfterTheHour.isEmpty)
        #expect(sleepersAfter == 0)
    }

    /// The Mac's time a pass runs at, where the test does not say: before any file's date, so a file nothing claimed is
    /// always too recent to delete and only a mark or a reference decides.
    static let moment = Date(timeIntervalSince1970: 1_000_000)

    /// A pass over the harness's store, staging folder and inbox, as a new process's would be.
    static func sweep(_ harness: SendHarness) -> StagedMediaSweep {
        StagedMediaSweep(readers: harness.readers, staging: harness.staging, inbox: harness.inbox)
    }

    /// The staging writer's names in the harness's staging folder.
    static func stagedNames(_ harness: SendHarness) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: harness.staging.path(percentEncoded: false)).filter { $0 != "spill" }.sorted()
    }

    /// Every file under the send context's temporary plaintext folder.
    static func plaintextFiles(_ harness: SendHarness) throws -> [String] {
        let root = harness.context.temporary.url
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return []
        }
        return walker.compactMap { item in
            guard let url = item as? URL, (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                return nil
            }
            return url.lastPathComponent
        }
    }

    /// The modification date of `file`.
    static func modified(_ file: StagedUpload, in harness: SendHarness) -> Date {
        let url = file.url(in: harness.staging)
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// The live holds of sent files.
    static func holds(_ harness: SendHarness) async throws -> [IntentID] {
        try await harness.readers.read { snapshot throws(StoreFailure) in
            try snapshot.query(SweepTestQuery.holds, NoBindings()).compactMap { try? IntentID(bytes: $0) }
        }.value
    }

    /// How many intent rows the store holds.
    static func intentCount(_ harness: SendHarness) async throws -> Int64 {
        Int64(try await harness.readers.read { snapshot throws(StoreFailure) in try snapshot.query(SweepTestQuery.all, NoBindings()) }.value.count)
    }

    /// Ends every hold as its window's end does: the succeeded hold's row is deleted (`SucceededRetention.delete`).
    static func endHolds(in harness: SendHarness) async throws {
        try await harness.write { txn throws(StoreFailure) in try txn.execute(SweepTestStatement.endHolds, NoBindings(), effect: .bookkeeping) }
    }
}

/// The hold rows these tests delete.
private enum SweepTestStatement: StoreStatement {
    /// Deletes every hold.
    case endHolds

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM intent WHERE kind = 'sync.stagedMedia'" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// The intent rows these tests read.
private enum SweepTestQuery: StoreQuery {
    /// The holds' intent IDs.
    case holds
    /// Every intent's ID.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The intent ID bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .holds: "SELECT intent_id FROM intent WHERE kind = 'sync.stagedMedia'"
        case .all: "SELECT intent_id FROM intent"
        }
    }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
