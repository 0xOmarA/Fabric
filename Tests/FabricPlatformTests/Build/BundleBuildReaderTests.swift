import FabricNotify
import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The build identity (PN 1.2.2, 1.4): the running build is the one loaded at launch, the disk build is read anew
/// and changes with an update in place, a bundle without the key or with a malformed value is refused, and the watch
/// notices a rewritten and a replaced `Info.plist`.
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
        let changes = reader.diskChanges()

        // Act
        try BuildFixture.writeInfo(build: BuildFixture.second, in: bundle)
        let rewrite = await StreamCollection.collect(1, from: changes)

        // Assert
        #expect(rewrite == [DiskBuildChange()])
    }

    /// When an update removes the bundle and moves a new one into its place, as `bundle.sh` does, the watch yields
    /// for the removal and again when the new bundle appears, whose build the reader then reads.
    @Test func watchNoticesARemovedAndReplacedBundle() async throws {
        // Arrange
        let bundle = try BuildFixture.bundle(build: BuildFixture.first)
        let reader = BundleBuildReader(bundle: try #require(Bundle(url: bundle)))
        let staged = try BuildFixture.bundle(build: BuildFixture.second)
        let changes = reader.diskChanges()

        // Act
        try FileManager.default.removeItem(at: bundle)
        let removed = await StreamCollection.collect(1, from: changes)
        try FileManager.default.moveItem(at: staged, to: bundle)
        let replaced = await StreamCollection.collect(1, from: changes)
        let disk = try reader.diskBuild()

        // Assert
        #expect(removed == [DiskBuildChange()])
        #expect(replaced == [DiskBuildChange()])
        #expect(disk == BuildStamp(bytes: Array(repeating: 0xab, count: 16)))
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
