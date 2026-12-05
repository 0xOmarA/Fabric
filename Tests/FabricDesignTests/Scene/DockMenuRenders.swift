import AppKit
import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// The Dock menu as the production builder makes it from its item model (DESIGN.md 3.28.2, C-46): four accounts, one of
/// them unreadable and one locked (C-229), both activity sections at their five-item cap with a long conversation name, then Show All Mentions
/// and its account submenu, drawn light and dark by `MenuPicture` (an open menu is the system's window and cannot be
/// rendered offscreen, DESIGN.md 5.4), each written as a picture of its own.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DockMenuRenders {
    /// The first account.
    static let personal = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// The second account.
    static let work = try! AccountKey("fedcba9876543210fedcba9876543210")
    /// The account whose store cannot be read now.
    static let archive = try! AccountKey("11111111111111111111111111111111")
    /// The locked account.
    static let locked = try! AccountKey("22222222222222222222222222222222")

    /// A conversation of `account` named `name`, `recency` newer than the others with a smaller one.
    static func conversation(_ account: AccountKey, _ name: String, recency: Int64) -> DockConversation {
        DockConversation(account: account, room: try! RoomId("!\(name.filter(\.isLetter))\(recency):example.org"), name: name, recency: recency)
    }

    /// The facts the menu is built from: six conversations in each section, so each shows its cap of five.
    static func facts() throws -> DockMenuFacts {
        let long = "Quarterly planning for the design systems working group and its guests"
        let names = ["Design review", long, "Research", "Lighting", "Workshop", "Sketches"]
        let mentions = names.enumerated().map { index, name in conversation(personal, name, recency: Int64(20 - index)) }
        let undelivered = names.prefix(3).enumerated().map { index, name in conversation(work, name, recency: Int64(10 - index)) }
            + names.suffix(3).enumerated().map { index, name in conversation(personal, name, recency: Int64(5 - index)) }
        return DockMenuFacts(
            accounts: [
                DockAccount(
                    key: personal, user: try UserId("@noor:example.org"), name: "Noor Haddad", standing: .readable, mentions: mentions,
                    undelivered: Array(undelivered.suffix(3))),
                DockAccount(
                    key: work, user: try UserId("@noor:work.example"), name: "Noor at Work", standing: .readable, mentions: [],
                    undelivered: Array(undelivered.prefix(3))),
                DockAccount(
                    key: archive, user: try UserId("@noor:archive.example"), name: "@noor:archive.example", standing: .storeUnavailable,
                    mentions: [], undelivered: []),
                DockAccount(
                    key: locked, user: try UserId("@noor:locked.example"), name: "@noor:locked.example", standing: .locked, mentions: [],
                    undelivered: []),
            ], newMessageEnabled: true)
    }

    /// How many conversation rows follow each section header before the next separator or header.
    static func rowsPerSection(of menu: NSMenu) -> [Int] {
        var counts: [Int] = []
        for item in menu.items {
            if item.isSectionHeader {
                counts.append(0)
            } else if item.isSeparatorItem || item.hasSubmenu {
                continue
            } else if !counts.isEmpty, item.target != nil, item.title != "New Message", item.title != "Show All Mentions" {
                counts[counts.count - 1] += 1
            }
        }
        return counts
    }

    /// Writes `image` as a PNG at `url`.
    static func write(_ image: CGImage, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}
