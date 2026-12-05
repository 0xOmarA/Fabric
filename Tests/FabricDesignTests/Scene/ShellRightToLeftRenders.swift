import AppKit
import FabricAppRole
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The shell in a right-to-left language (DESIGN.md 3.0, 3.3.2, 3.3.3, 3.25.3), rendered and checked from a window built
/// right to left from its start, as an app launched in such a language builds it. AppKit reads the layout and writing
/// direction once per process, before its first window, so a direction given to the views of a window already built
/// leaves the title bar left to right (the traffic lights at the left edge) and text of natural alignment at the left.
/// The render therefore runs in a child process of its own (`ShellRightToLeftChild`), started with the system's
/// right-to-left pseudolanguage (`AppleTextDirection` and `NSForceRightToLeftWritingDirection`) as its launch arguments,
/// so AppKit has the direction before the bundle's first font; each test here starts one, waits for its exit and reads what it wrote.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ShellRightToLeftRenders {

    /// A window launched in a right-to-left language puts the ring mirror over the list pane (DESIGN.md 3.25.3): its
    /// right edge 8 pt before the rail's left edge, inside the window. The window is the one an app launched in such a
    /// language builds, with the application's own direction right to left, which a test that gives the views the
    /// direction after the window was built (`ringMirrorSitsAtTheFootOfTheListPaneRightToLeft`) does not have; the
    /// child process checks the placement and this test reads its exit.
    @Test func ringMirrorSitsOverTheListPaneInAWindowLaunchedRightToLeft() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "ring-right-to-left")

        // Act
        let child = try await RightToLeftChild.run("childPlacesTheRingMirrorOverTheListPane", into: folder.url)

        // Assert
        #expect(child.status == 0, "\(child.log)")
    }
}

/// The child side of `ShellRightToLeftRenders`: its tests run only in the process `RightToLeftChild.run(_:into:)`
/// started, and do nothing in an ordinary run.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ShellRightToLeftChild {
    /// Takes the right-to-left direction before AppKit reads it, then renders design-review at 1440 x 900, light and
    /// dark, into the folder the parent named (`FABRIC_DESIGN_RENDERS`).
    @Test(.enabled(if: RightToLeftChild.isChild))
    func childRendersTheShellRightToLeft() async throws {
        // Arrange
        let direction = RightToLeftChild.takeRightToLeft()
        try #require(direction == .rightToLeft, "AppKit took its layout direction before the child set right to left")
        let folder = try DesignRenders.folder(named: "shell-right-to-left")

        // Act
        let run = try await DesignScene.run(seeding: ShellRenders.parts) { scene, corpus in
            await scene.show(try #require(corpus.manifest.rooms[.designReview]), in: corpus.session)
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s3", state: "shell-right-to-left", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            return outputs
        }

        // Assert
        #expect(run.value.count == 2)
    }

    /// Takes the right-to-left direction before AppKit reads it, then lets Ben's call ring (design corpus row 23) while
    /// his conversation shows at 1440 x 900, and places the mirror where the window's own ring anchor puts it: its right
    /// edge 8 pt before the rail's left edge, all of it over the list pane and inside the window.
    @Test(.enabled(if: RightToLeftChild.isChild))
    func childPlacesTheRingMirrorOverTheListPane() async throws {
        // Arrange
        let direction = RightToLeftChild.takeRightToLeft()
        try #require(direction == .rightToLeft, "AppKit took its layout direction before the child set right to left")

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await DesignCorpus(scene: scene, session: session).seed(parts: [.row(.calls)])
            let ben = try #require(manifest.rooms[.benDirect])
            await scene.show(ben, in: session)
            try await scene.settle("Ben's call rings") { session.calls.coordinator.ringPanel(for: ben) != nil }
            let window = try #require(scene.window)
            let controller = try #require(scene.composition.window)
            window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: DesignSize.standard.width, height: DesignSize.standard.height)), display: false)
            window.contentView?.layoutSubtreeIfNeeded()
            let panel = try #require(session.calls.coordinator.ringPanel(for: ben))
            panel.place(session.calls.coordinator.ringAnchor(), display: .held)
            let list = controller.split.listItem.viewController.view
            return RingPlacement(
                mirror: window.convertFromScreen(panel.panel.frame), rail: controller.shell.rail.convert(controller.shell.rail.bounds, to: nil),
                list: list.convert(list.bounds, to: nil), content: try #require(window.contentView).bounds, field: controller.shell.field.userInterfaceLayoutDirection)
        }

        // Assert
        let placed = run.value
        #expect(placed.field == .rightToLeft)
        #expect(placed.mirror.maxX == placed.rail.minX - 8, "\(placed.mirror) \(placed.rail)")
        #expect(placed.mirror.minX >= placed.list.minX && placed.mirror.maxX <= placed.list.maxX, "\(placed.mirror) \(placed.list)")
        #expect(placed.mirror.minX >= 0 && placed.mirror.maxX <= placed.content.maxX, "\(placed.mirror) \(placed.content)")
    }
}

/// Where the ring mirror sits in a window launched right to left, in the window's coordinates.
struct RingPlacement: Sendable {
    /// The mirror.
    let mirror: CGRect
    /// The rail.
    let rail: CGRect
    /// The list pane.
    let list: CGRect
    /// The window's content.
    let content: CGRect
    /// The shell's layout direction.
    let field: NSUserInterfaceLayoutDirection
}

/// The child process of a right-to-left test: this same test bundle, started again through the Swift Testing helper
/// with a filter that selects one test of `ShellRightToLeftChild`, told by its environment that it is the child and
/// where to write its renders.
enum RightToLeftChild {
    /// The environment value that marks the child.
    nonisolated static let variable = "FABRIC_SHELL_RIGHT_TO_LEFT_CHILD"

    /// Whether this process is the child.
    nonisolated static var isChild: Bool {
        ProcessInfo.processInfo.environment[variable] == "1"
    }

    /// The right-to-left pseudolanguage's launch arguments, which the child starts with. They put the direction in the
    /// argument domain before the bundle loads: every test process warms up its fonts as its bundle loads (CoreText,
    /// `FabricTestFontWarmUp.c`), and a direction set in the process after that first font is never AppKit's.
    nonisolated static let launchArguments = ["-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES"]

    /// Gives the process the right-to-left pseudolanguage's layout and writing direction, as its launch arguments
    /// (`launchArguments`) already did; the application's layout direction afterwards, which is right to left only
    /// when AppKit took the direction from those arguments or had not read it before.
    @MainActor
    static func takeRightToLeft() -> NSUserInterfaceLayoutDirection {
        var domain = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        domain["AppleTextDirection"] = true
        domain["NSForceRightToLeftWritingDirection"] = true
        UserDefaults.standard.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
        return NSApplication.shared.userInterfaceLayoutDirection
    }

    /// Runs the child test `test` of `ShellRightToLeftChild`, its renders written into `folder`, until it exits; its exit
    /// status and what it printed (kept in `folder` as `right-to-left-child.log`). The exit is awaited through the
    /// process's termination handler, which is set before the child starts.
    static func run(_ test: String, into folder: URL) async throws -> RightToLeftChildEnd {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "--test-bundle-path"), flag + 1 < arguments.count, let helper = arguments.first else {
            throw RightToLeftChildFailure.unsupportedRunner(arguments)
        }
        let bundle = arguments[flag + 1]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let logURL = folder.appending(path: "right-to-left-child.log")
        FileManager.default.createFile(atPath: logURL.path(percentEncoded: false), contents: nil)
        let log = try FileHandle(forWritingTo: logURL)
        let process = Process()
        process.executableURL = URL(filePath: helper)
        process.arguments = ["--test-bundle-path", bundle, "--filter", "ShellRightToLeftChild/\(test)", bundle, "--testing-library", "swift-testing"]
            + launchArguments
        var environment = ProcessInfo.processInfo.environment
        environment[variable] = "1"
        environment["FABRIC_DESIGN_RENDERS"] = folder.path(percentEncoded: false)
        environment["FABRIC_PENDING_WAITS"] = nil
        process.environment = environment
        process.standardOutput = log
        process.standardError = log
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { ended in
                continuation.resume(returning: ended.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        try log.close()
        return RightToLeftChildEnd(status: status, log: (try? String(contentsOf: logURL, encoding: .utf8)) ?? "")
    }
}

/// How the child ended.
struct RightToLeftChildEnd: Sendable {
    /// Its exit status: 0 once its test passed.
    let status: Int32
    /// What it printed.
    let log: String
}

/// Why the child could not start.
enum RightToLeftChildFailure: Error {
    /// The test process was not started by the Swift Testing helper with a bundle path, so the bundle cannot be run
    /// again.
    case unsupportedRunner([String])
}
