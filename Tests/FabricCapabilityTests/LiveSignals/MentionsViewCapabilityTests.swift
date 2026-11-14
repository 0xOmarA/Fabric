import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The rail's Mentions view through the app as it ships, on tuwunel and on Synapse (DESIGN.md 3.5.3, 3.5.6): Bob
/// mentions Alice in two rooms from nio; the rail's Mentions tab counts the two rooms; a click where a mouse lands on
/// the tab shows both messages, newest first; Return on a row opens its room at the message, Mentions staying the view;
/// reading the room in the window clears its count.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MentionsViewCapabilityTests {
    /// Two mentions in two rooms: count 2, both listed newest first, a row opens its room at the message, and once Alice
    /// has read the room the tab counts 1.
    @Test(arguments: HomeserverKind.allCases) func mentionsInTwoRoomsAreCountedListedOpenedAndCleared(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let plans = try await bob.createRoom(named: "Plans", members: [alice])
            let lunch = try await bob.createRoom(named: "Lunch", members: [alice])
            let alicesName = try await scenario.server.displayName(of: alice.userID, as: alice)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let window = try app.window
            let first = try await bob.sendMention(of: alice.userID, named: alicesName, saying: "can you review the plan?", to: plans)
            let second = try await bob.sendMention(of: alice.userID, named: alicesName, saying: "noon works?", to: lunch)
            try await app.settle("the Mentions tab counting both rooms") { window.shell.rail.mentionsTile?.markCount == 2 }

            // Act
            let tile = try #require(window.shell.rail.mentionsTile)
            let reachedTab = try await Self.click(tile, in: app)
            try await app.settle("both mentions listed") { window.mentionsList?.displayed.count == 2 }
            let listed = window.mentionsList?.displayed.map(\.id)
            let list = try #require(window.mentionsList)
            list.view.layoutSubtreeIfNeeded()
            let row = try #require(list.table.view(atColumn: 0, row: 1, makeIfNecessary: true))
            let reachedRow = try await Self.click(row, in: app)
            #expect(reachedRow, "the click at the first mention's row did not land on it")
            try await app.settle("Plans open at Bob's first mention") {
                window.session?.shownRoom == plans && (try? app.shownItem(first)) != nil
            }
            let stillMentions = window.session?.listView.tab == .mentions && window.mentionsList != nil
            try await app.attend()
            try await app.settle("the window brought forward with the mention on screen") { true }
            try await scenario.server.timeline.advance(by: AttentionFacts.seenDwell)
            try await app.settle("Plans read: the Mentions tab counts only Lunch") { window.shell.rail.mentionsTile?.markCount == 1 }
            let atServer = try await scenario.server.served(plans, as: alice).highlights

            // Assert
            #expect(reachedTab)
            #expect(listed == [second, first])
            #expect(stillMentions)
            #expect(window.shell.rail.mentionsTile?.markCount == 1)
            #expect(atServer == 0)
        }
    }

    /// Bob mentioned Alice before she signed in on this Mac and then wrote 25 more messages, so neither the first sync's
    /// 20-event window nor this device's notification ledger ever saw the mention: the Mentions list loads it from the
    /// server's notifications list when its end comes into view, and its end line then says the server holds nothing
    /// older.
    @Test(arguments: HomeserverKind.allCases) func aMentionFromBeforeSignInLoadsFromTheServerAtTheListsEnd(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let archive = try await bob.createRoom(named: "Archive", members: [alice])
            let alicesName = try await scenario.server.displayName(of: alice.userID, as: alice)
            let old = try await bob.sendMention(of: alice.userID, named: alicesName, saying: "did the old plan land?", to: archive)
            for number in 1...25 {
                _ = try await bob.sendText("later message \(number)", to: archive)
            }
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let window = try app.window
            try await app.settle("the Mentions tab counting the archive") { window.shell.rail.mentionsTile?.markCount == 1 }

            // Act
            let tile = try #require(window.shell.rail.mentionsTile)
            let reachedTab = try await Self.click(tile, in: app)
            try await app.settle("the server's mention listed and the list ended") {
                window.mentionsList?.displayed.map(\.id) == [old] && window.mentionsList?.older == OlderMentions.none
            }
            let line = window.mentionsList?.endLine

            // Assert
            #expect(reachedTab)
            #expect(window.mentionsList?.displayed.map(\.id) == [old])
            #expect(line == "No older mentions.")
        }
    }

    /// Clicks `view` of the app's window where a mouse at its centre lands (`RailClickCompositionTests.click`'s way): the
    /// window's hit test from its centre must reach it, or for a row's cell the Mentions table at that row (a table takes
    /// the clicks on its rows and finds the row from the point); then a button is pressed as a click presses it, and a
    /// row is chosen and opened with Return. Returns whether the point landed on it.
    static func click(_ view: NSView, in app: CapabilityApp) async throws -> Bool {
        let controller = try app.window
        let window = try #require(controller.window)
        window.contentView?.layoutSubtreeIfNeeded()
        let centre = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let hit = window.contentView?.hitTest(centre)
        if let button = view as? NSButton {
            guard let hit, hit === button || hit.isDescendant(of: button) else {
                return false
            }
            button.performClick(nil)
        } else {
            let table = try #require(controller.mentionsList?.table)
            let row = table.row(for: view)
            guard row >= 0, let hit, hit === table || hit.isDescendant(of: table), table.row(at: table.convert(centre, from: nil)) == row else {
                return false
            }
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.keyDown(with: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)))
        }
        try await app.settle("the click handled") { true }
        return true
    }
}
