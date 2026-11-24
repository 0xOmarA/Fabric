import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import QuartzCore
import Testing

/// Switching what the rail shows happens in one frame (the owner's recording of 2026-11-24, "two things moving, but
/// they're not moving at the same rate"; DECISIONS.md, Motion): the tile marked, the list pane's background and the
/// list's rows always belong to the same view, and no layer of the rail or the list pane animates. On develop a40a0a385c
/// a click on DMs marked DMs and turned the pane slate while Home's rows still showed, the rows came at the list's next
/// read, and the pane's width then eased for a quarter of a second; a space tile was ringed before its rows came.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RailTabSwitchOneFrameCompositionTests {
    /// A way to change what the rail shows.
    enum Step: CustomStringConvertible {
        /// A click on the choice's tile.
        case click(RailActiveTileCompositionTests.Choice)
        /// The menu command its key equivalent sends.
        case key(RailActiveTileCompositionTests.Choice)

        /// The step as the failure names it.
        var description: String {
            switch self {
            case .click(let choice): "click \(choice)"
            case .key(let choice): "key \(choice)"
            }
        }

        /// The choice the step shows.
        var choice: RailActiveTileCompositionTests.Choice {
            switch self {
            case .click(let choice), .key(let choice): choice
            }
        }
    }

    /// What the window shows now, as one line: the tiles drawn chosen, the pane's background, the list's view and rows,
    /// and any animation on a layer of the rail's tiles or the list pane.
    static func frame(of open: OpenWindow) -> String {
        open.window.window?.contentView?.layoutSubtreeIfNeeded()
        let chosen = RailActiveTileCompositionTests.drawnActive(in: open).map(\.description)
        let wash: String =
            switch open.window.shell.listPane.wash.sidebarPalette {
            case .workspace: "workspace"
            case .directMessages: "dms"
            }
        let list: String
        if let mentions = open.window.mentionsList, mentions.view.isDescendant(of: open.window.shell.view), !mentions.view.isHiddenOrHasHiddenAncestor {
            list = "mentions"
        } else {
            switch open.session.list.scope {
            case .account: list = "home"
            case .directMessages: list = "dms"
            case .space(let space, _, _): list = space.rawValue == "!space:fabric.test" ? "work" : "play"
            }
        }
        let tiles = open.window.shell.rail.tabTiles + open.session.rail.tiles
        let layers = tiles.compactMap(\.layer) + [open.window.shell.listPane.view.layer, open.window.shell.listPane.wash.layer].compactMap { $0 }
        let moving = layers.flatMap { Self.animations(in: $0) }
        return "tile \(chosen.joined(separator: "+")) | wash \(wash) | list \(list) \(open.session.list.table.numberOfRows) | moving \(moving)"
    }

    /// The animation keys on `layer` and its sublayers.
    static func animations(in layer: CALayer) -> [String] {
        (layer.animationKeys() ?? []) + (layer.sublayers ?? []).flatMap { animations(in: $0) }
    }

    /// Whether `frame` shows one view whole: one tile, the list of that view on its background (the DMs' slate for DMs,
    /// the workspace's for every other), and nothing moving.
    static func isWhole(_ frame: String) -> Bool {
        let parts = frame.components(separatedBy: " | ")
        guard parts.count == 4 else {
            return false
        }
        let tile = parts[0].replacingOccurrences(of: "tile ", with: "")
        let wash = parts[1].replacingOccurrences(of: "wash ", with: "")
        let list = parts[2].split(separator: " ").dropFirst().first.map(String.init) ?? ""
        return tile == list && wash == (tile == "dms" ? "dms" : "workspace") && parts[3] == "moving []"
    }

    /// Takes `step` in `open`'s window.
    static func take(_ step: Step, in open: OpenWindow) throws {
        switch step {
        case .click(let choice):
            let tile = try RailActiveTileCompositionTests.tile(choice, in: open)
            tile.sendAction(tile.action, to: tile.target)
        case .key(let choice):
            let command: MenuCommand =
                switch choice {
                case .home: .home
                case .dms: .directMessages
                case .mentions: .mentions
                case .work: .space(.one)
                case .play: .space(.two)
                }
            open.window.perform(command)
        }
    }

    /// Two conversations and the spaces Work and Play: Home, DMs, Mentions and both spaces, by their tiles and by their
    /// keys' commands, each from a different view. Every turn the test sees, from the step to rest, shows one view whole,
    /// and each step changes the window once.
    @Test func everyTurnShowsOneViewWhole() async throws {
        // Arrange
        let open = try await RailActiveTileCompositionTests.launch()
        let steps: [Step] = [
            .click(.dms), .click(.mentions), .click(.work), .click(.dms), .click(.play), .click(.home),
            .key(.mentions), .key(.work), .key(.play), .key(.dms), .key(.home),
        ]
        var frames: [String] = []
        var changes: [String: Int] = [:]
        _ = await open.scene.rest()
        frames.append(Self.frame(of: open))

        // Act
        for step in steps {
            let before = frames.count
            let record = {
                let now = Self.frame(of: open)
                if frames.last != now {
                    frames.append(now)
                }
            }
            try Self.take(step, in: open)
            record()
            await open.scene.settle {
                record()
                return frames.last.map { $0.hasPrefix("tile \(step.choice) |") && Self.isWhole($0) } ?? false
            }
            _ = await open.scene.rest()
            record()
            changes["\(step)"] = frames.count - before
        }
        await open.close()

        // Assert
        #expect(frames.allSatisfy(Self.isWhole), "\(frames.filter { !Self.isWhole($0) }) in \(frames)")
        #expect(changes.values.allSatisfy { $0 == 1 }, "each step changes the window once: \(changes) in \(frames)")
    }
}
