import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The account tile's menu and the own-profile menu as the production window builds them for two signed-in accounts
/// (C-135: no still showed the selected account, another account's unread mark or the own-profile menu), drawn light and
/// dark by `MenuPicture` (an open menu is the system's window and cannot be rendered offscreen, DESIGN.md 5.4).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountMenuRenders {
    /// Both menus render in both appearances: the window's account is the one item checked, the other account carries
    /// its unread mark, and the own-profile menu has its items.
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
            let accounts = window.accountMenu()
            let profile = window.profileMenu()
            var written: [URL] = []
            for (name, menu) in [("account-menu", accounts), ("profile-menu", profile)] {
                for dark in [false, true] {
                    let appearance = try #require(NSAppearance(named: dark ? .darkAqua : .aqua))
                    let image = try #require(MenuPicture(menu: menu).image(scale: 2, appearance: appearance))
                    let url = folder.url.appending(path: "account-menus/\(name).\(dark ? "dark" : "light").png")
                    try DockMenuRenders.write(image, to: url)
                    written.append(url)
                }
            }
            let checked = accounts.items.filter { $0.state == .on }.compactMap { $0.representedObject as? String }
            let marked = accounts.items.filter { $0.badge != nil }.compactMap { $0.representedObject as? String }
            return (written, checked, marked, first.rawValue, second.rawValue, profile.items.filter { !$0.isSeparatorItem }.count)
        }

        // Assert
        let (written, checked, marked, first, second, profileItems) = run.value
        #expect(written.count == 4)
        #expect(written.allSatisfy { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
        #expect(checked == [first])
        #expect(marked.contains(second))
        #expect(profileItems > 0)
    }
}
