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
    /// design-review shown at 1440 x 900, light and dark (`rightToLeftMirrorsTheShell`): the corpus account has spaces,
    /// and they are tiles inside the rail, which runs along the window's right edge with nothing beyond it (one column,
    /// the owner's word of 2026-11-13); the list pane meets the rail on
    /// its left, the conversation card fills the rest to 4 pt before the left edge, and the band's search field ends
    /// where the conversation card does. The title bar is the real one: the traffic lights at the right edge (close
    /// outermost), Help centred 21 pt from the left edge, and Back and Forward after the search field, Back's right
    /// edge clear of the arrows' 84 pt floor and of the traffic lights. Inside the shell every part Fabric places by hand
    /// mirrors too (DESIGN.md 3.0): the search field's placeholder ends 29 pt before the field's right end; the list
    /// header's name ends 20 pt from the list pane's right edge with Filter and New Message at its left end, and the rows'
    /// names end 48 pt from it (a section header's name ends there in dark and 20 pt from it in light, the owner's light
    /// capture); the conversation header's title stands in the card left of the star, which is at the
    /// card's right end, and the tabs the window serves read Files, Pins, Threads and Messages from the left, each
    /// holding its label (Pins its count after it); the messages' avatars end 20 pt from
    /// the card's right edge; "New" sits 20 pt from its left edge; and the composer's Send is at the box's left end. All
    /// read back from the renders' sidecars.
    @Test func shellRendersRightToLeft() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "shell-right-to-left")

        // Act
        let child = try await RightToLeftChild.run("childRendersTheShellRightToLeft", into: folder.url)
        let keys = try RenderSet.a.appearances.map { try RenderKey(surface: "s3", state: "shell-right-to-left", appearance: $0) }
        let sidecars = try keys.map { key in
            try RenderSidecar(json: JSONDocument.parse(Array(try Data(contentsOf: key.sidecarURL(in: folder.url)))).root)
        }
        for (key, reference) in zip(keys, ["owner/01-dm-messages-light.jpg", "owner/02-dm-composer-dark.png"]) {
            try Self.sideBySide(key, in: folder.url, reference: reference)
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
            let spaces = try #require(frame(ShellIdentifier.spaceRegion.rawValue))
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
            #expect(abs(rail.x - 1368) < 0.5 && abs(rail.x + rail.width - width) < 0.5, "\(rail)")
            #expect(abs(spaces.x - rail.x) < 0.5 && abs(spaces.width - rail.width) < 0.5, "\(spaces) \(rail)")
            #expect(abs(list.x + list.width - 1368) < 0.5 && abs(list.x - 1108) < 0.5, "\(list)")
            #expect(abs(card.x - 4) < 0.5 && abs(card.x + card.width - list.x) < 0.5, "\(card)")
            #expect(abs(search.x + search.width - (card.x + card.width)) < 0.5, "\(search) \(card)")
            #expect(lights.allSatisfy { $0.x > width - 84 }, "\(lights)")
            #expect(close.x > zoom.x, "\(close) \(zoom)")
            #expect(abs(help.x + help.width / 2 - 21) < 0.5, "\(help)")
            #expect(forward.x >= search.x + search.width && back.x > forward.x, "\(search) \(forward) \(back)")
            #expect(back.x + back.width <= width - 84, "\(back)")
            #expect(lights.allSatisfy { back.x + back.width < $0.x }, "\(back) \(lights)")
            func runs(_ text: String) -> [(view: SidecarView, run: SidecarTextRun)] {
                views.flatMap { view in view.textRuns.filter { $0.text == text }.map { (view, $0) } }
            }
            let placeholder = try #require(sidecar.drawnText.first { $0.role == "placeholder" })
            #expect(abs(placeholder.frame.x + placeholder.frame.width - (search.x + search.width - 29)) < 0.5, "\(placeholder.frame) \(search)")
            #expect(placeholder.frame.x >= search.x + 22, "\(placeholder.frame) \(search)")
            let scope = try #require(runs("example.org").first { $0.view.frame.y < 100 }).view.frame
            #expect(abs(scope.x + scope.width - 2 - (list.x + list.width - 20)) < 0.5, "\(scope) \(list)")
            let headerButtons = views.filter { $0.className.hasSuffix(".ListHeaderButton") }
            #expect(headerButtons.count == 2 && headerButtons.allSatisfy { $0.frame.x + $0.frame.width <= list.x + 70 }, "\(headerButtons.map(\.frame))")
            let rowNames = views.filter { $0.className.hasSuffix(".RowLabel") && $0.frame.y > 100 && $0.frame.x >= list.x && !$0.textRuns.isEmpty }
            let namesAt48 = rowNames.filter { abs($0.frame.x + $0.frame.width - 2 - (list.x + list.width - 48)) < 0.5 }
            let namesAt20 = rowNames.filter { abs($0.frame.x + $0.frame.width - 2 - (list.x + list.width - 20)) < 0.5 }
            #expect(namesAt48.count > namesAt20.count && namesAt48.count + namesAt20.count == rowNames.count, "\(rowNames.map(\.frame))")
            let title = try #require(runs("Design Review").first { $0.view.className == "NSTextField" && $0.view.frame.y < card.y + 40 }).view.frame
            let glyphButtons = views.filter { $0.className.hasSuffix(".HeaderGlyphButton") && $0.frame.y < card.y + 40 }.map(\.frame)
            let star = try #require(glyphButtons.max { $0.x < $1.x })
            #expect(title.x >= card.x && title.x + title.width < star.x && star.x + star.width > card.x + card.width - 40, "\(title) \(star)")
            let tabs = views.filter { $0.className.hasSuffix(".HeaderTabButton") }
            let labels = tabs.sorted { $0.frame.x < $1.frame.x }.map { $0.textRuns.map(\.text).joined() }
            #expect(labels.map { String($0.prefix { $0 != "\u{2009}" }) } == ["Files", "Pins", "Threads", "Messages"], "\(labels) \(tabs.map(\.frame))")
            for tab in tabs {
                for run in tab.textRuns {
                    #expect(run.frame.x > tab.frame.x - 2 && run.frame.x + run.frame.width <= tab.frame.x + tab.frame.width + 3, "\(run.text) \(run.frame) in \(tab.frame)")
                }
            }
            let messagesTab = try #require(tabs.first { $0.textRuns.first?.text == "Messages" })
            #expect(tabs.allSatisfy { $0.frame.x <= messagesTab.frame.x }, "\(tabs.map(\.frame))")
            let avatars = views.filter { $0.className.hasSuffix(".AvatarView") && $0.frame.width == 36 && $0.frame.x >= card.x && $0.frame.x < card.x + card.width }
            #expect(!avatars.isEmpty && avatars.allSatisfy { abs($0.frame.x + $0.frame.width - (card.x + card.width - 20)) < 0.5 }, "\(avatars.map(\.frame))")
            let newLine = try #require(runs("New").first).run.frame
            #expect(abs(newLine.x - (card.x + 20)) < 0.5, "\(newLine)")
            let send = try #require(frame("fabric.part.composer-send"))
            #expect(send.x < card.x + 60, "\(send)")
        }
    }

    /// Writes the render of `key` beside the owner's capture at `reference` (relative to the Slack references), next to
    /// the render, when the capture is on this Mac: Slack has no right-to-left layout, so the pair shows the mirrored
    /// shell against the left-to-right one it mirrors.
    static func sideBySide(_ key: RenderKey, in folder: URL, reference: String) throws {
        let capture = DesignPaths.mainCheckout(of: DesignRepository.root).appending(path: ".build/design-refs/slack/\(reference)")
        guard FileManager.default.fileExists(atPath: capture.path(percentEncoded: false)) else {
            return
        }
        let render = key.pngURL(in: folder)
        let name = "\(key.state).\(key.appearance.rawValue).side-by-side.png"
        try SideBySide.write(reference: capture, render: render, to: render.deletingLastPathComponent().appending(path: name))
    }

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
