import AppKit
import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// The live Dock menu, including the account subtitles and the fallback when the account list is unavailable.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DockMenuRenders {
    /// Review the failure cap, long names and New Message in both appearances.
    @Test(arguments: [false, true])
    func dockMenuDrawsItsAvailableActions(dark: Bool) throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "dock-menu").url.appending(path: "dock-menu")
        let personal = try AccountKey("0123456789abcdef0123456789abcdef")
        let work = try AccountKey("fedcba9876543210fedcba9876543210")
        let names = ["Design review", "Quarterly planning for the design systems working group and its guests", "Research", "Lighting", "Workshop", "Sketches"]
        let failures = try names.enumerated().map { index, name in
            DockConversation(account: index < 3 ? work : personal, room: try RoomId("!room\(index):example.org"), name: name, recency: Int64(10 - index))
        }
        let accounts = [
            DockAccount(key: personal, name: "Noor Haddad", undelivered: Array(failures.suffix(3))),
            DockAccount(key: work, name: "Noor at Work", undelivered: Array(failures.prefix(3))),
        ]

        // Act
        let full = try render(DockMenuFacts(accounts: accounts, newMessageEnabled: true), named: "dock-menu", dark: dark, in: folder)
        let offline = try render(DockMenuFacts(accounts: [], newMessageEnabled: false, accountsReadable: false), named: "dock-menu-accounts", dark: dark, in: folder)

        // Assert
        #expect(full.items.compactMap(\.subtitle) == ["Noor at Work", "Noor at Work", "Noor at Work", "Noor Haddad", "Noor Haddad"])
        #expect(offline.items.first?.isEnabled == false && offline.items.last?.isEnabled == false)
    }

    /// Render the AppKit items with the same painter as an open message menu.
    private func render(_ facts: DockMenuFacts, named name: String, dark: Bool, in folder: URL) throws -> NSMenu {
        let menu = DockMenuBuilder.menu(facts, open: { _, _ in }, newMessage: {})
        let appearance = try #require(NSAppearance(named: dark ? .darkAqua : .aqua))
        let image = try #require(MenuPicture(menu: menu).image(scale: 2, appearance: appearance))
        let url = folder.appending(path: "\(name).\(dark ? "dark" : "light").png")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return menu
    }
}
