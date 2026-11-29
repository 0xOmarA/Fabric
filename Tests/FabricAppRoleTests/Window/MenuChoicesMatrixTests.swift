import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The menu bar's choices across the account's standing (DESIGN.md 3.29, C-229: no state showed the menu bar's whole
/// set of current choices for each standing): every shown item of every menu, enabled or not, for a full account over a
/// conversation, the same account once locked and a guest over a conversation, swept as AppKit validates them and
/// written as one table, `menu-choices.md`, into the scratch folder, or into the folder `FABRIC_MENU_MATRIX` names, for
/// a review to read beside the renders.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MenuChoicesMatrixTests {
    /// Mistake: a standing whose menus were never looked at together. Fails if a standing's sweep is empty, the table is
    /// not written, or the locked account, whose page hides the list and the conversation (3.20.6), offers anything
    /// beyond the app, its window, its text and Help: with the locked rule of the shell's items removed it also offered
    /// Unread, Show Joins and Leaves, Mark as Read, Copy Link to Conversation and Go to Favourite.
    @Test func theMenuBarsChoicesAreRecordedForEachStanding() async throws {
        // Arrange
        let member = try await OpenWindow.launch(rooms: 2, messages: 1)
        try await member.showRoomWithRows(member.rooms[0])
        var sweeps: [(standing: String, entries: [MenuSweep.Entry])] = []

        // Act
        sweeps.append(("Full account, over a conversation", Self.shown(in: member)))
        member.scene.transport.answer(
            .get, AccountRestrictionCompositionTests.syncPath, status: 401, body: AccountRestrictionCompositionTests.lockedBody)
        AccountRestrictionCompositionTests.refuseTheOwnersStartAsLocked(on: member.scene.transport)
        await member.scene.settle { member.window.lockedSlots.state == LockedAccountState.locked }
        sweeps.append(("Locked", Self.shown(in: member)))
        await member.close()
        let guest = try await OpenWindow.launch(rooms: 1, messages: 1, access: .guest)
        try await guest.showRoomWithRows(guest.rooms[0])
        sweeps.append(("Guest, over a conversation", Self.shown(in: guest)))
        await guest.close()
        let url = try Self.folder().appending(path: "menu-choices.md")
        try Self.table(sweeps).write(to: url, atomically: true, encoding: .utf8)

        // Assert
        let lockedOffers = Set(sweeps[1].entries.filter { $0.enabled && $0.target != nil }.map(\.path)).subtracting(Self.processWide)
        #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        #expect(sweeps.allSatisfy { !$0.entries.isEmpty }, "\(sweeps.map { "\($0.standing): \($0.entries.count)" })")
        #expect(lockedOffers == Self.lockedOffers, "beyond: \(lockedOffers.subtracting(Self.lockedOffers).sorted()), missing: \(Self.lockedOffers.subtracting(lockedOffers).sorted())")
    }

    /// What a locked account's menu bar offers: the app, its window, text and Help, and nothing of its conversations.
    static let lockedOffers: Set<String> = [
        "Fabric › Settings…", "Fabric › Hide Others", "Fabric › Quit Fabric", "File › Close Window",
        "Edit › Spelling and Grammar › Show Spelling and Grammar", "Edit › Emoji & Symbols", "View › Hide Sidebar", "View › Bigger", "View › Smaller",
        "Conversation › Tags › New Tag…", "Window › Minimize", "Window › Zoom", "Window › Fabric", "Help › Fabric Help", "Help › Keyboard Shortcuts",
        "Help › Export Logs…", "Help › Report a Problem…",
    ]

    /// Items AppKit enables by the windows the whole process has open, not by the account's standing: Bring All to Front
    /// is offered once another test of the same process has left a window, so the locked comparison leaves it out.
    static let processWide: Set<String> = ["Window › Bring All to Front"]

    /// Every shown item of the window's menu bar, validated from the window's first responder.
    static func shown(in open: OpenWindow) -> [MenuSweep.Entry] {
        MenuSweep(window: open.window).entries(from: open.window.window?.firstResponder).filter { !$0.hidden && !$0.item.isSeparatorItem }
    }

    /// One table: a row per item path, a column per standing, each cell "enabled", "disabled" or "—" (not shown).
    static func table(_ sweeps: [(standing: String, entries: [MenuSweep.Entry])]) -> String {
        var paths: [String] = []
        for sweep in sweeps {
            for entry in sweep.entries where !paths.contains(entry.path) {
                paths.append(entry.path)
            }
        }
        let head = "| Item | " + sweeps.map(\.standing).joined(separator: " | ") + " |"
        let rule = "|" + String(repeating: " --- |", count: sweeps.count + 1)
        let rows = paths.map { path in
            let cells = sweeps.map { sweep in
                guard let entry = sweep.entries.first(where: { $0.path == path }) else { return "—" }
                return entry.enabled && entry.target != nil ? "enabled" : "disabled"
            }
            return "| \(path) | " + cells.joined(separator: " | ") + " |"
        }
        return (["# The menu bar's choices by standing", "", head, rule] + rows).joined(separator: "\n") + "\n"
    }

    /// Where the table goes: the folder `FABRIC_MENU_MATRIX` names, else a new scratch folder.
    static func folder() throws -> URL {
        if let root = ProcessInfo.processInfo.environment["FABRIC_MENU_MATRIX"], !root.isEmpty {
            let url = URL(filePath: root, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        return try TestScratch.newFolder(named: "menu-choices")
    }
}
