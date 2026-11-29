import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
@testable import FabricUI
import Foundation
import Testing

/// The account tile's menu and the own-profile menu as the production window opens them for two signed-in accounts
/// (C-135: no still showed the selected account, another account's unread mark or the own-profile menu): the rail's
/// tiles are pressed and the window drawn with the menu card open over it, light and dark, as the person sees it
/// (N28M-19: a drawing of a system menu showed the profile menu's header in a disabled item's ink, which the card never
/// uses).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountMenuRenders {
    /// Both menus render in both appearances: the window's account is the one item checked, the other account carries
    /// its unread mark, and the own-profile menu's header names the person in the card's full ink, as dark as its items'
    /// words in light and as bright in dark.
    @Test func accountAndProfileMenusRender() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "account-menus")

        // Act
        let run = try await DesignScene.run(seeding: [.row(.cast)]) { scene, corpus in
            let window = try #require(scene.composition.window)
            let first = corpus.session.surface.key
            try await scene.settle("another registered account") { window.signedInAccounts.contains { $0.key != first } }
            let second = try #require(window.signedInAccounts.first { $0.key != first }).key
            window.accountBadges[second] = .activity
            let rail = window.shell.rail
            var outputs: [(name: String, output: RenderOutput, header: NSRect, item: NSRect)] = []
            var checked: [String] = []
            var marked: [String] = []
            var profileItems = 0
            for (name, tile) in [("account-menu", rail.accountTile), ("profile-menu", rail.profileTile)] {
                await scene.operate("scene.openRailMenu") { tile.performClick(nil) }
                let card = try #require(MenuCard.showing(in: scene.window), "\(name) opened no menu card")
                let menu = card.view.cardMenu
                if name == "account-menu" {
                    checked = menu.items.filter { $0.state == .on }.compactMap { $0.representedObject as? String }
                    marked = menu.items.filter { $0.badge != nil }.compactMap { $0.representedObject as? String }
                } else {
                    profileItems = menu.items.filter { !$0.isSeparatorItem }.count
                }
                let firstItem = menu.items.firstIndex { !$0.isSeparatorItem && $0.isEnabled } ?? 0
                let header = card.view.convert(card.view.drawnFrame(ofItem: 0), to: nil)
                let item = card.view.convert(card.view.drawnFrame(ofItem: firstItem), to: nil)
                for appearance in RenderSet.a.appearances {
                    try await ShellRenders.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "account-menus", state: name, appearance: appearance)
                    outputs.append((name, try await scene.render(RenderRequest(key: key), into: folder), header, item))
                }
                await scene.operate("scene.closeRailMenu") { card.close(.cancelled) }
            }
            return (outputs, checked, marked, first.rawValue, second.rawValue, profileItems)
        }

        // Assert
        let (outputs, checked, marked, first, second, profileItems) = run.value
        #expect(outputs.count == 4)
        #expect(outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.output.png.path(percentEncoded: false)) })
        #expect(checked == [first])
        #expect(marked.contains(second))
        #expect(profileItems > 0)
        for entry in outputs where entry.name == "profile-menu" {
            let dark = entry.output.sidecar.render.appearance == .dark
            let header = Self.strongestInk(in: entry.header, of: entry.output, dark: dark)
            let item = Self.strongestInk(in: entry.item, of: entry.output, dark: dark)
            #expect(abs(header - item) < 0.15, "\(entry.output.sidecar.render): the header's words reach \(header), an item's \(item)")
        }
    }

    /// The strongest ink of the words in `row` (window coordinates) of `output`'s picture, its title line past the
    /// picture slot: the least luminance in light, the greatest in dark.
    static func strongestInk(in row: NSRect, of output: RenderOutput, dark: Bool) -> Double {
        let pixels = output.criticPixels
        let scale = Double(pixels.scale)
        let height = Double(output.sidecar.render.size.height)
        let top = height - Double(row.maxY)
        let luminances = (Int(top * scale)..<Int((top + 24) * scale)).flatMap { y in
            (Int((Double(row.minX) + 52) * scale)..<Int((Double(row.maxX) - 24) * scale)).compactMap { x in
                pixels.colour(x: x, y: y)?.relativeLuminance
            }
        }
        return (dark ? luminances.max() : luminances.min()) ?? (dark ? 0 : 1)
    }
}
