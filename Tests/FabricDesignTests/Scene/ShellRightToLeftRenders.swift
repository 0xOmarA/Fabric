import AppKit
import FabricAppRole
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The shell in a right-to-left language (DESIGN.md 3.0, 3.3.2, 3.3.3), rendered from a window built right to left from
/// its start, as an app launched in such a language builds it. AppKit reads the layout and writing direction once per
/// process, before its first window, so a direction given to the views of a window already built leaves the title bar
/// left to right (the traffic lights at the left edge) and text of natural alignment at the left. The render therefore
/// runs in a child process of its own (`ShellRightToLeftChild`), which takes the system's right-to-left pseudolanguage
/// (`AppleTextDirection` and `NSForceRightToLeftWritingDirection`) before AppKit draws anything; this test starts it,
/// waits for its exit and reads the renders it wrote.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ShellRightToLeftRenders {
    /// design-review shown at 1440 x 900, light and dark (`rightToLeftMirrorsTheShell`): the corpus account has spaces,
    /// so their column runs along the window's right edge and the rail just inside it, the list pane meets the rail on
    /// its left, the conversation card fills the rest to 4 pt before the left edge, and the band's search field ends
    /// where the conversation card does. The title bar is the real one: the traffic lights at the right edge (close
    /// outermost), Help centred 21 pt from the left edge, and Back and Forward after the search field, Back's right
    /// edge clear of the arrows' 84 pt floor and of the traffic lights. All read back from the renders' sidecars.
    @Test func shellRendersRightToLeft() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "shell-right-to-left")

        // Act
        let child = try await RightToLeftChild.run(into: folder.url)
        let sidecars = try RenderSet.a.appearances.map { appearance in
            let key = try RenderKey(surface: "s3", state: "shell-right-to-left", appearance: appearance)
            return try RenderSidecar(json: JSONDocument.parse(Array(try Data(contentsOf: key.sidecarURL(in: folder.url)))).root)
        }

        // Assert
        #expect(child.status == 0, "\(child.log)")
        #expect(sidecars.count == 2)
        for sidecar in sidecars {
            let views = sidecar.views.filter { $0.visibility == .shown }
            func frame(_ identifier: String) -> DesignRect? {
                views.first { $0.identifier == identifier }?.frame
            }
            func widget(_ className: String) -> DesignRect? {
                views.first { $0.className == className }?.frame
            }
            let width = 1440.0
            let column = try #require(frame(ShellIdentifier.spaceColumn.rawValue))
            let rail = try #require(frame(ShellIdentifier.rail.rawValue))
            let list = try #require(frame(ShellIdentifier.listPane.rawValue))
            let card = try #require(frame(ShellIdentifier.conversationCard.rawValue))
            let search = try #require(frame("fabric.toolbar.search"))
            let back = try #require(frame("fabric.toolbar.back"))
            let forward = try #require(frame("fabric.toolbar.forward"))
            let help = try #require(frame("fabric.toolbar.help"))
            let close = try #require(widget("_NSThemeCloseWidget"))
            let zoom = try #require(widget("_NSThemeZoomWidget"))
            let lights = [close, zoom, try #require(widget("_NSThemeWidget"))]
            #expect(abs(column.x - 1376) < 0.5 && abs(column.x + column.width - width) < 0.5, "\(column)")
            #expect(abs(rail.x - 1304) < 0.5 && abs(rail.x + rail.width - 1376) < 0.5, "\(rail)")
            #expect(abs(list.x + list.width - 1304) < 0.5 && abs(list.x - 1044) < 0.5, "\(list)")
            #expect(abs(card.x - 4) < 0.5 && abs(card.x + card.width - list.x) < 0.5, "\(card)")
            #expect(abs(search.x + search.width - (card.x + card.width)) < 0.5, "\(search) \(card)")
            #expect(lights.allSatisfy { $0.x > width - 84 }, "\(lights)")
            #expect(close.x > zoom.x, "\(close) \(zoom)")
            #expect(abs(help.x + help.width / 2 - 21) < 0.5, "\(help)")
            #expect(forward.x >= search.x + search.width && back.x > forward.x, "\(search) \(forward) \(back)")
            #expect(back.x + back.width <= width - 84, "\(back)")
            #expect(lights.allSatisfy { back.x + back.width < $0.x }, "\(back) \(lights)")
        }
    }
}

/// The child side of `ShellRightToLeftRenders`: its test runs only in the process `RightToLeftChild.run(into:)`
/// started, and does nothing in an ordinary run.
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
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await DesignCorpus(scene: scene, session: session).seed(parts: ShellRenders.parts)
            await scene.show(try #require(manifest.rooms[.designReview]), in: session)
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
}

/// The child process of the right-to-left render: this same test bundle, started again through the Swift Testing
/// helper with a filter that selects only `ShellRightToLeftChild`, told by its environment that it is the child and
/// where to write its renders.
enum RightToLeftChild {
    /// The environment value that marks the child.
    nonisolated static let variable = "FABRIC_SHELL_RIGHT_TO_LEFT_CHILD"

    /// Whether this process is the child.
    nonisolated static var isChild: Bool {
        ProcessInfo.processInfo.environment[variable] == "1"
    }

    /// Gives the process the right-to-left pseudolanguage's layout and writing direction, as its launch arguments
    /// would; the application's layout direction afterwards, which is right to left only when AppKit had not read it
    /// before.
    @MainActor
    static func takeRightToLeft() -> NSUserInterfaceLayoutDirection {
        var domain = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        domain["AppleTextDirection"] = true
        domain["NSForceRightToLeftWritingDirection"] = true
        UserDefaults.standard.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
        return NSApplication.shared.userInterfaceLayoutDirection
    }

    /// Runs the child, its renders written into `folder`, until it exits; its exit status and what it printed (kept in
    /// `folder` as `right-to-left-child.log`). The exit is awaited through the process's termination handler, which is
    /// set before the child starts.
    static func run(into folder: URL) async throws -> RightToLeftChildEnd {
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
        process.arguments = ["--test-bundle-path", bundle, "--filter", "ShellRightToLeftChild", bundle, "--testing-library", "swift-testing"]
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
