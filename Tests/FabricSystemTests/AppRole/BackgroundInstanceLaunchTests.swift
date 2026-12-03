import AppKit
import FabricJSON
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// An automated launch delivers its signal without bringing either test process to the foreground.
@Suite(.scratchDirectory)
struct BackgroundInstanceLaunchTests {
    /// C100 `secondAutomatedLaunchSignalsFirstAndExitsWithoutWindow`: with the bundled app running on a root, a
    /// second instance launched through LaunchServices reports itself an activator that created no window and exits,
    /// while the first keeps running and draws no second first frame.
    @Test @MainActor func secondAutomatedLaunchSignalsFirstAndExitsWithoutWindow() async throws {
        // Arrange
        let bundle = try AppBundleRig.assemble(suite: "gui")
        defer { AppBundleRig.unregister(bundle) }
        let root = try TestScratch.newFolder(named: "app-root")
        let firstReport = try AppReport.make(named: "first")
        let secondReport = try AppReport.make(named: "second")
        let first = try await AppBundleRig.open(bundle, root: root, keychainRun: "w121-second", report: firstReport.file)
        defer { first.forceTerminate() }
        _ = try await firstReport.line("firstFrame", from: first) { _ in true }

        // Act
        #expect(first.activationPolicy == .accessory)
        #expect(!first.isActive)
        let second = try await AppBundleRig.open(bundle, root: root, keychainRun: "w121-second", report: secondReport.file)
        let activator = try await secondReport.line("activator", from: second) { _ in true }
        await AppBundleRig.awaitExit(second)
        #expect(first.activationPolicy == .accessory)
        #expect(!first.isActive)
        let firstRunning = !first.isTerminated
        await AppBundleRig.quitAwaitingExit(first, root: root)

        // Assert
        #expect(try activator.decode(Int64.self, at: "windows") == 0)
        #expect(try activator.decode(String.self, at: "outcome") == "signalledInBackground")
        #expect(secondReport.events == ["activator"])
        #expect(firstRunning)
        #expect(firstReport.events.filter { $0 == "firstFrame" }.count == 1)
    }
}
