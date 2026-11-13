import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The acceptance driver's in-app socket opens only for a test copy and only inside its data root: a bundle without
/// the suite mark is refused before anything is bound, whatever path it is given, and a test copy is refused a path
/// outside its data root or one that climbs out of it.
@Suite(.scratchDirectory)
@MainActor
struct SuiteDriverListenerTests {
    /// A bundle without `FabricTestSuite` in its `Info.plist` gets no socket, even for a path inside its data root,
    /// and nothing is created at that path.
    @Test func aBundleWithoutTheSuiteMarkGetsNoSocket() throws {
        // Arrange
        let bundle = try Self.bundle(suite: false)
        let root = try TestScratch.newFolder(named: "root")
        let socket = root.appending(path: "driver/socket", directoryHint: .notDirectory)

        // Act
        let refusal = Self.refusal(socket: socket, root: root, bundle: bundle)

        // Assert
        #expect(refusal == .notATestCopy)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "driver").path(percentEncoded: false)))
    }

    /// A test copy is refused a socket outside its data root, the data root itself, a path that climbs out of it, and
    /// one inside an account directory, whose folders only the store and the account's own code create.
    @Test func aTestCopyGetsNoSocketOutsideItsDataRoot() throws {
        // Arrange
        let bundle = try Self.bundle(suite: true)
        let root = try TestScratch.newFolder(named: "root")
        let elsewhere = try TestScratch.newFolder(named: "elsewhere")
        let paths = [
            elsewhere.appending(path: "socket", directoryHint: .notDirectory),
            URL(filePath: root.path(percentEncoded: false) + "/../elsewhere/socket", directoryHint: .notDirectory),
            root,
            root.appending(path: "accounts/AK1/socket", directoryHint: .notDirectory),
        ]

        // Act
        let refusals = paths.map { Self.refusal(socket: $0, root: root, bundle: bundle) }

        // Assert
        #expect(refusals == [.outsideDataRoot, .outsideDataRoot, .outsideDataRoot, .outsideDataRoot])
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "accounts").path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: elsewhere.appending(path: "socket").path(percentEncoded: false)))
    }

    /// The listener's refusal for `socket` in `root` of `bundle`, or nil when it started (and is stopped again).
    static func refusal(socket: URL, root: URL, bundle: Bundle) -> SuiteDriverListener.Refusal? {
        do {
            let listener = try SuiteDriverListener.start(socket: socket, root: root, bundle: bundle)
            listener.stop()
            return nil
        } catch {
            return error
        }
    }

    /// A bundle in the scratch folder whose `Info.plist` carries the suite mark when `suite` says so.
    static func bundle(suite: Bool) throws -> Bundle {
        let folder = try TestScratch.newFolder(named: suite ? "Suite.app" : "Shipping.app")
        let contents = folder.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleIdentifier": suite ? "app.fabric.test.suite" : "app.fabric.test.shipping", "CFBundlePackageType": "APPL"]
        if suite {
            info[SuiteDriverListener.suiteKey] = "gui"
        }
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appending(path: "Info.plist"))
        return try #require(Bundle(url: folder))
    }
}
