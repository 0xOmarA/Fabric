import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricJSON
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
            let row = try #require(list.table.rowView(atRow: try checkedRow(1, of: list.table.numberOfRows, "the Mentions list"), makeIfNecessary: true))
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

    /// Mentions from before Alice signed in on this Mac, which neither the first sync's 20-event windows nor this Mac's
    /// notification records hold: 21 of Bob's mentions in the Archive, then one in the thread of his first, then 21 plain
    /// messages; then, in an encrypted Secret where Alice's own push rule highlights everything, a message Bob encrypted
    /// before this Mac existed. Opening the Mentions tab asks the server's notifications list for its newest 20, which
    /// land newest first; scrolling to the end loads the other three below them, and the next end the server's last,
    /// empty page, after which the end line says older encrypted messages are still to be read here: the Secret holds a
    /// message this Mac cannot decrypt, and a mention inside one is never on the server's list. Listing them sends no receipt, read marker or
    /// typing notice and leaves the server's highlight counts as they were. The thread reply's row opens its thread at the
    /// root; the Secret's row, which this Mac cannot decrypt, says what its row in the conversation says.
    @Test(arguments: HomeserverKind.allCases) func olderMentionsLoadFromTheServerAPageAtATimeAtTheListsEnd(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let archive = try await bob.createRoom(named: "Archive", members: [alice])
            let alicesName = try await scenario.server.displayName(of: alice.userID, as: alice)
            var mentions: [EventId] = []
            for number in 1...21 {
                mentions.append(try await bob.sendMention(of: alice.userID, named: alicesName, saying: "point \(number)?", to: archive))
            }
            let threaded = try await bob.sendMention(of: alice.userID, named: alicesName, saying: "and in the thread?", inThreadOf: mentions[0], to: archive)
            for number in 1...21 {
                _ = try await bob.sendText("later message \(number)", to: archive)
            }
            let secret = try await bob.createRoom(named: "Secret", encryption: .encrypted, members: [alice])
            try await Self.highlightEverything(in: secret, for: alice, on: scenario)
            let sealed = try await bob.sendText("before this Mac existed", to: secret)
            let expected = [sealed, threaded] + mentions.reversed()
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            let window = try app.window
            try await app.settle("both conversations listed") {
                let listed = Set(session.listModel.content.items.map(\.id))
                return listed.contains(archive) && listed.contains(secret)
            }
            let highlightsBefore = try await scenario.server.served(archive, as: alice).highlights
            let mark = try await app.listener.logMark()

            // Act
            let tile = try #require(window.shell.rail.mentionsTile)
            let reachedTab = try await Self.click(tile, in: app)
            try await app.settle("the server's newest page listed") { window.mentionsList?.displayed.count == 20 }
            let list = try #require(window.mentionsList)
            let firstPage = list.displayed.map(\.id)
            let olderAfterFirst = list.older
            let asksAfterFirst = try await Self.notificationRequests(app, since: mark)
            try await Self.scrollToEnd(list, in: app)
            try await app.settle("the second page listed below the first") { list.displayed.count == expected.count }
            try await Self.scrollToEnd(list, in: app)
            try await app.settle("the list's end said") { list.older == OlderMentions.none }
            let shown = list.displayed.map(\.id)
            let line = list.endLine
            let log = try await app.listener.log(since: mark)
            let highlightsAfter = try await scenario.server.served(archive, as: alice).highlights
            let sealedRow = try #require(list.displayed.first { $0.id == sealed })
            let sealedWords = list.words(of: sealedRow)
            let threadRow = try #require(list.displayed.firstIndex { $0.id == threaded })
            let reachedThreadRow = try await Self.click(row: threadRow, of: list, in: app)
            try await app.settle("the thread open at its root") {
                (try? app.window.threadCard.content?.root) == mentions[0] && (try? app.shownThreadItem(threaded)) != nil
            }
            let sealedIndex = try #require(list.displayed.firstIndex { $0.id == sealed })
            let reachedSealedRow = try await Self.click(row: sealedIndex, of: list, in: app)
            try await app.settle("the Secret open at the sealed message") { (try? app.shownItem(sealed)) != nil }
            let inTimeline = try #require(try app.shownItem(sealed))

            // Assert
            let sent = log.filter { entry in ["PUT", "POST"].contains(entry.method) && ["/receipt/", "/read_markers", "/typing/"].contains { entry.path.contains($0) } }
            #expect(reachedTab)
            #expect(firstPage == Array(expected.prefix(20)))
            #expect(olderAfterFirst != OlderMentions.none && olderAfterFirst != .unsupported)
            #expect(asksAfterFirst == 1)
            #expect(shown == expected)
            #expect(line == "Older encrypted messages are checked for mentions once this Mac can read them.")
            #expect(sent.isEmpty, "sent while listing: \(sent.map(\.path))")
            #expect(highlightsAfter == highlightsBefore)
            #expect(reachedThreadRow && reachedSealedRow)
            guard case .shown(.undecryptable(_, let reason)) = sealedRow.event, case .undecryptable(_, let shownReason) = inTimeline.content else {
                Issue.record("the sealed message reads \(sealedRow.event) in the list and \(inTimeline.content) in the conversation")
                return
            }
            #expect(reason == shownReason)
            #expect(sealedWords.excerpt == UndecryptableText.line(of: shownReason))
        }
    }

    /// A server without the notifications list (the listener answers it 404 `M_UNRECOGNIZED`): the Mentions list asks it
    /// once and ends where it ends without it, "No Mentions" and no end line, no error. The launch opens no
    /// conversation, so the archive's mention stays unread back.
    @Test(arguments: HomeserverKind.allCases) func aServerWithoutTheNotificationsListEndsTheListAsBefore(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let archive = try await bob.createRoom(named: "Archive", members: [alice])
            let alicesName = try await scenario.server.displayName(of: alice.userID, as: alice)
            _ = try await bob.sendMention(of: alice.userID, named: alicesName, saying: "did the old plan land?", to: archive)
            for number in 1...21 {
                _ = try await bob.sendText("later message \(number)", to: archive)
            }
            let lobby = try await bob.createRoom(named: "Lobby", members: [alice])
            _ = try await bob.sendText("Welcome", to: lobby)
            let app = try await scenario.launchApp()
            _ = try await app.listener.addRule(
                ProxyMatch(method: .get, path: "/notifications$"),
                .replace(ReplacementResponse(status: 404, body: .json(["errcode": "M_UNRECOGNIZED", "error": "Unrecognized request"])), forward: .never))
            let session = try await app.signIn(alice)
            let window = try app.window
            try await app.settle("the archive listed") { session.listModel.content.items.contains { $0.id == archive } }
            let mark = try await app.listener.logMark()

            // Act
            let reachedTab = try await Self.click(try #require(window.shell.rail.mentionsTile), in: app)
            try await app.settle("the list ended") { window.mentionsList?.older == .unsupported }
            let list = try #require(window.mentionsList)
            list.view.layoutSubtreeIfNeeded()
            try await app.settle("the list at rest") { true }
            let asks = try await Self.notificationRequests(app, since: mark)
            let showsEmptyState = list.showsEmptyState
            let endLine = list.endLine
            let rows = list.table.numberOfRows

            // Assert
            #expect(reachedTab)
            #expect(asks == 1)
            #expect(showsEmptyState)
            #expect(endLine == nil)
            #expect(rows == 0)
        }
    }

    /// Alice's own override rule that highlights every event of `room`, written at the server as another client of hers
    /// writes it, so the server lists an encrypted message there among her highlights.
    static func highlightEverything(in room: RoomId, for alice: TestAccount, on scenario: CapabilityScenario) async throws {
        let path = "/_matrix/client/v3/pushrules/global/override/fabric.test.everything"
        let rule: JSONValue = [
            "conditions": [["kind": "event_match", "key": "room_id", "pattern": .string(room.rawValue)]],
            "actions": ["notify", ["set_tweak": "highlight"]],
        ]
        _ = try await scenario.server.tenant.request(RawAdminRequest(method: .put, path: path, body: rule), as: alice)
            .requiring(status: 200..<300, path: path)
    }

    /// The `/notifications` requests the app made since `mark`.
    static func notificationRequests(_ app: CapabilityApp, since mark: Int) async throws -> Int {
        try await app.listener.log(since: mark).filter { $0.path.hasSuffix("/notifications") }.count
    }

    /// Scrolls row `row` of the Mentions list into view, then clicks it where a mouse lands (`click(_:in:)`). A mention's
    /// row view is its cell (it has no cell view, so VoiceOver reads the card), so the click goes to the row view.
    static func click(row: Int, of list: MentionsListViewController, in app: CapabilityApp) async throws -> Bool {
        list.table.scrollRowToVisible(row)
        list.view.layoutSubtreeIfNeeded()
        return try await click(try #require(list.table.rowView(atRow: row, makeIfNecessary: true)), in: app)
    }

    /// Scrolls the Mentions list to its end as the person does: the end line comes into view and the table builds its
    /// cell, which asks for the next page.
    static func scrollToEnd(_ list: MentionsListViewController, in app: CapabilityApp) async throws {
        let last = list.table.numberOfRows - 1
        list.table.scrollRowToVisible(last)
        list.view.layoutSubtreeIfNeeded()
        _ = list.table.view(atColumn: 0, row: last, makeIfNecessary: true)
        try await app.settle("the list scrolled to its end") { true }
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
