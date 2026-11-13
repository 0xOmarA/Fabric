import AppKit
import FabricAppRole
import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// `FABRIC_SUITE_CHOOSE=<folder>`: a test copy answers every request for a file from that folder without a panel, so an
/// acceptance row can attach, import, export and pick a photo on the owner's Mac; a production bundle ignores it and
/// keeps the system panels.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SuiteFileChoiceTests {
    /// A bundle without the suite mark ignores the setting: its requests go to the system panels.
    @Test func productionBundleIgnoresTheChooseFolder() throws {
        // Arrange
        let environment = [FileChoiceSource.variable: "/Users/someone/choose"]

        // Act
        let options = try AppLaunchOptions.read(bundle: Bundle(for: ChooseBundleMarker.self), arguments: ["Fabric"], environment: environment)

        // Assert
        #expect(options.files == .panels)
        #expect(AppLaunchOptions.production.files == .panels)
    }

    /// A test copy reads the folder (an absolute path only), and the parts the app builds from it answer every request
    /// from that folder: the form chooser's import, Choose Photo… and save, and the composer's Photos… and Files… in the
    /// conversation's box and the thread's. Without the folder every request would reach the system panels, so the test
    /// stops before asking when the setting was not read.
    @Test func suiteBundleAnswersEveryRequestFromTheFolder() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "choose")
        for name in ["two.pdf", "one.png"] {
            try Data(name.utf8).write(to: folder.appending(path: name))
        }
        let environment = [FileChoiceSource.variable: folder.path(percentEncoded: false)]
        let options = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: AppLaunchOptionsTests.isolated(environment), benchmarks: .excluded)
        let relative = try AppLaunchOptions.suite(
            arguments: ["Fabric"], environment: AppLaunchOptionsTests.isolated([FileChoiceSource.variable: "choose"]), benchmarks: .excluded)
        try #require(options.files == .folder(URL(filePath: folder.path(percentEncoded: false), directoryHint: .isDirectory)))
        let scene = try AppScene()
        var sceneParts = scene.parts
        sceneParts.panels = options.files.panels
        let mainWindow = MainWindowController(parts: sceneParts)
        let shown = ChooseShownWindow.make()
        var names: [[String]] = []
        let take: @MainActor (URL?) -> Void = { names.append($0.map { [$0.lastPathComponent] } ?? []) }
        let takeAll: @MainActor ([URL]) -> Void = { names.append($0.map(\.lastPathComponent)) }

        // Act
        let parts = InterfaceParts.production(
            recording: LoggedLaunchRecording(), frames: DisplayLinkFrames(), time: scene.time.timeSource, devices: options.devices, paths: scene.paths,
            files: options.files)
        parts.chooser.chooseImportSource(on: shown, chosen: take)
        parts.chooser.choosePicture(on: shown, chosen: take)
        parts.chooser.chooseExportDestination(suggestedName: "fabric-logs.txt", on: shown, chosen: take)
        parts.panels.choose(.openFiles(visual: false), on: shown, chosen: takeAll)
        mainWindow.pane.composerSurface.choose(true, shown, takeAll)
        mainWindow.threadCard.composerSurface.choose(false, shown, takeAll)

        // Assert
        #expect(relative.files == .panels)
        #expect(names == [["one.png"], ["one.png"], ["fabric-logs.txt"], ["one.png", "two.pdf"], ["one.png", "two.pdf"], ["one.png", "two.pdf"]])
    }
}

/// A class of the test bundle, whose `Info.plist` has no `FabricTestSuite` key.
private final class ChooseBundleMarker {}

/// A window that says it is on screen and never reaches it, and never begins a sheet.
private final class ChooseShownWindow: NSWindow {
    /// Always on screen, as far as the code under test can tell.
    override var isVisible: Bool {
        true
    }

    /// A sheet begun here is dropped, so a panel that should not have been asked for never shows.
    override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {}

    /// A titled window that says it is on screen.
    static func make() -> ChooseShownWindow {
        let window = ChooseShownWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }
}
