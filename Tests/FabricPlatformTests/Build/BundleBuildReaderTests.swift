import FabricCore
import FabricNotify
import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The build identity (PN 1.2.2, 1.4): the running build is the one loaded at launch, the disk build is read anew
/// and changes with an update in place, a bundle without the key or with a malformed value is refused, and the watch
/// notices a rewritten and a replaced `Info.plist`, looking for a missing one once a second of manual time for at most
/// a minute.
@Suite(.scratchDirectory)
struct BundleBuildReaderTests {
    /// The running build keeps the launch's value while the disk build reads the updated file.
    @Test func diskBuildFollowsAnUpdateWhileTheRunningBuildStays() throws {
        // Arrange
        let bundle = try BuildFixture.bundle(build: BuildFixture.first)
        let reader = BundleBuildReader(bundle: try #require(Bundle(url: bundle)))
        let running = try reader.runningBuild()

        // Act
        try BuildFixture.writeInfo(build: BuildFixture.second, in: bundle)
        let disk = try reader.diskBuild()
        let stillRunning = try reader.runningBuild()

        // Assert
        #expect(running == BuildStamp(bytes: Array(0..<16)))
        #expect(stillRunning == running)
        #expect(disk == BuildStamp(bytes: Array(repeating: 0xab, count: 16)))
    }

    /// A missing key, an upper-case or short value and an unreadable file are typed errors.
    @Test func absentMalformedAndUnreadableBuildsAreRefused() throws {
        // Arrange
        let absent = try BuildFixture.bundle(build: nil)
        let upper = try BuildFixture.bundle(build: BuildFixture.first.uppercased())
        let short = try BuildFixture.bundle(build: "abcd")
        let missing = try TestScratch.newFolder(named: "Missing.app")

        // Act
        let errors = [absent, upper, short, missing].map { url -> BuildReadError? in
            do throws(BuildReadError) {
                _ = try BundleBuildReader(bundle: Bundle(url: url) ?? .main).diskBuild()
                return nil
            } catch {
                return error
            }
        }

        // Assert
        #expect(errors == [.absent, .malformed, .malformed, .unreadable])
    }

    /// The watch yields when the plist is rewritten in place.
    @Test func watchNoticesARewrite() async throws {
        // Arrange
        let bundle = try BuildFixture.bundle(build: BuildFixture.first)
        let reader = BundleBuildReader(bundle: try #require(Bundle(url: bundle)))
        let changes = reader.diskChanges(time: ManualTimeSource().timeSource)

        // Act
        try BuildFixture.writeInfo(build: BuildFixture.second, in: bundle)
        let rewrite = await StreamCollection.collect(1, from: changes)

        // Assert
        #expect(rewrite == [DiskBuildChange()])
    }

    /// `bundle.sh` removes the bundle and moves the new one into place: the deletion yields, the watch finds no file and
    /// looks again exactly one second of manual time later (not at 999 ms), and that look finds the new bundle's plist
    /// and yields, so the disk build reads the update.
    @Test func plistWatchRetriesOnceAfterExactlyOneSecondOfManualTime() async throws {
        // Arrange
        let time = ManualTimeSource()
        let clock = time.clock(of: .continuous)
        let bundle = try BuildFixture.bundle(build: BuildFixture.first)
        let replacement = try BuildFixture.bundle(build: BuildFixture.second)
        let reader = BundleBuildReader(bundle: try #require(Bundle(url: bundle)))
        var changes = reader.diskChanges(time: time.timeSource).makeAsyncIterator()
        try FileManager.default.removeItem(at: bundle)
        let deletion = await changes.next()
        await clock.sleepers(atLeast: 1)

        // Act
        await time.advance(by: .milliseconds(999))
        let beforeTheSecond = time.sleeperCount
        try FileManager.default.moveItem(at: replacement, to: bundle)
        await time.advance(by: .milliseconds(1))
        let afterTheSecond = time.sleeperCount
        try #require(afterTheSecond == 0)
        let reappearance = await changes.next()
        let disk = try reader.diskBuild()

        // Assert
        #expect(deletion == DiskBuildChange())
        #expect(beforeTheSecond == 1)
        #expect(afterTheSecond == 0)
        #expect(reappearance == DiskBuildChange())
        #expect(disk == BuildStamp(bytes: Array(repeating: 0xab, count: 16)))
    }

    /// A plist that never comes back is looked for 60 times, a second of manual time apart, and then left to the
    /// agent's safety pass: after a minute no look is pending and the watch has yielded nothing but the deletion.
    @Test func plistWatchStopsLookingAfterSixtyLooksOfManualTime() async throws {
        // Arrange
        let time = ManualTimeSource()
        let clock = time.clock(of: .continuous)
        let bundle = try BuildFixture.bundle(build: BuildFixture.first)
        let reader = BundleBuildReader(bundle: try #require(Bundle(url: bundle)))
        let watch = reader.diskChanges(time: time.timeSource)
        let pair = TrackedStream<DiskBuildChange>.makeStream()
        let forwarding = Task {
            for await change in watch {
                pair.continuation.yield(change)
            }
            pair.continuation.finish()
        }
        var changes = pair.stream.makeAsyncIterator()
        try FileManager.default.removeItem(at: bundle)
        _ = await changes.next()
        await clock.sleepers(atLeast: 1)

        // Act
        var pending: [Int] = []
        for _ in 0..<60 {
            await time.advance(by: .seconds(1))
            pending.append(time.sleeperCount)
        }
        forwarding.cancel()
        let after = await changes.next()

        // Assert
        #expect(pending == Array(repeating: 1, count: 59) + [0])
        #expect(after == nil)
    }

    /// Ending the stream while the watch looks for a missing plist cancels the pending look.
    @Test func endingThePlistWatchCancelsItsPendingLook() async throws {
        // Arrange
        let time = ManualTimeSource()
        let clock = time.clock(of: .continuous)
        let bundle = try BuildFixture.bundle(build: BuildFixture.first)
        let reader = BundleBuildReader(bundle: try #require(Bundle(url: bundle)))
        var changes: TrackedStream<DiskBuildChange>.Iterator? = reader.diskChanges(time: time.timeSource).makeAsyncIterator()
        try FileManager.default.removeItem(at: bundle)
        _ = await changes?.next()
        await clock.sleepers(atLeast: 1)
        let pendingBefore = time.sleeperCount

        // Act
        changes = nil
        await time.settle()
        let pendingAfter = time.sleeperCount

        // Assert
        #expect(pendingBefore == 1)
        #expect(pendingAfter == 0)
    }
}

/// Bundle folders of the build reader tests.
enum BuildFixture {
    /// Bytes 0 to 15.
    static let first = "000102030405060708090a0b0c0d0e0f"
    /// Sixteen bytes 0xab.
    static let second = String(repeating: "ab", count: 16)

    /// A bundle folder `Fabric.app` whose `Info.plist` has `build` as `FabricBuildID` (none when nil).
    static func bundle(build: String?) throws -> URL {
        let bundle = try TestScratch.newFolder(named: "bundle").appending(path: "Fabric.app")
        try FileManager.default.createDirectory(at: bundle.appending(path: "Contents"), withIntermediateDirectories: true)
        try writeInfo(build: build, in: bundle)
        return bundle
    }

    /// Writes `Contents/Info.plist` atomically.
    static func writeInfo(build: String?, in bundle: URL) throws {
        var info: [String: String] = ["CFBundleIdentifier": "app.fabric.test.build", "CFBundlePackageType": "APPL"]
        info["FabricBuildID"] = build
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: bundle.appending(path: "Contents").appending(path: "Info.plist"), options: .atomic)
    }
}
