import AppKit
import FabricAppRole
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// What the window tells other people at launch about conversations with unread messages (DECISIONS rule 3: nothing
/// another person sees happens because the app chose something for the person). A stand-in person attends the window
/// throughout, so the receipt gate is open: anything the window would send for what it shows, it sends. The requests are
/// read at the test server: read receipts (public and private), fully-read markers and typing notices.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LaunchTellsNobodyTests {
    /// The older conversation, with an unread message from Alice.
    nonisolated static let older = try! RoomId("!room0:fabric.test")
    /// The conversation with the newest activity, with an unread message from Alice.
    nonisolated static let newest = try! RoomId("!room1:fabric.test")

    /// Alice's unread messages, the newest in `newest`.
    static func unread() -> [SceneMessage] {
        [
            SceneMessage.text("$older-unread:fabric.test", in: older, body: "Are you there?", at: 1_700_000_200_000),
            SceneMessage.text("$newest-unread:fabric.test", in: newest, body: "A newer conversation", at: 1_700_000_300_000),
        ]
    }

    /// The read receipts, fully-read markers and typing notices the server received.
    static func toldOthers(_ open: OpenWindow) -> [String] {
        open.scene.transport.paths.filter { $0.contains("/receipt/") || $0.contains("/read_markers") || $0.contains("/typing/") }
    }

    /// Whether `badge` still counts something unread, so the row is bold.
    static func unread(_ badge: RoomBadge?) -> Bool {
        badge.map { $0 != .none && $0 != .notCounted } == true
    }

    /// Keeps the window open and attended for ten times the dwell after which a shown message counts as seen.
    static func attendLong(_ open: OpenWindow) async {
        _ = await open.scene.rest()
        await open.scene.time.advance(by: AttentionFacts.seenDwell * 10)
        _ = await open.scene.rest()
    }

    /// A relaunch with the conversation last open on this Mac remembered shows it again, but the app opened it, not the
    /// person in this session: no receipt, marker or typing reaches the server, its row stays bold and its New line stays
    /// above the unread message (the person's own earlier message marks where they read to).
    @Test func aRelaunchShowsTheRememberedConversationAndTellsNobodyItWasRead() async throws {
        let attending = SuiteAttention(.attended)
        let own = SceneMessage.ownText("$own-earlier:fabric.test", in: Self.newest, body: "Morning", at: 1_700_000_150_000)
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, extra: [own] + Self.unread(), attention: .standIn(attending)) { scene, account in
            try await scene.select(Self.newest, of: account.key)
        }

        await open.scene.settle { open.session.shownRoom == Self.newest && !open.window.timeline.displayed.isEmpty }
        await open.scene.settle { open.session.listModel.content.items.allSatisfy { $0.badge != .notCounted } }
        await Self.attendLong(open)
        let shown = open.session.shownRoom
        let told = Self.toldOthers(open)
        let badge = open.session.listModel.content.items.first { $0.id == Self.newest }?.badge
        let newLine = open.window.timeline.displayed.contains { $0.id == .readMarker }
        await open.close()

        #expect(shown == Self.newest)
        #expect(told.isEmpty, "sent for a conversation the app restored: \(told)")
        #expect(Self.unread(badge), "the restored conversation's row: \(String(describing: badge))")
        #expect(newLine, "the restored conversation lost its New line")
    }

    @Test(arguments: [38, 97])
    func theRememberedConversationAppearsWithoutMarkingItRead(index: Int) async throws {
        let target = try RoomId("!room\(index):fabric.test")
        let open = try await OpenWindow.launch(rooms: index + 4, messages: 1, attention: .standIn(SuiteAttention(.attended))) { scene, account in
            try await scene.select(target, of: account.key)
        }
        let list = open.session.list
        await open.scene.settle { open.session.shownRoom == target && list.row(of: target) != nil }
        await Self.attendLong(open)
        let selected = try #require(list.row(of: target))
        let row = list.table.rect(ofRow: selected)
        #expect(list.table.selectedRow == selected)
        #expect(list.table.visibleRect.contains(row), "Restored room at \(row), viewport \(list.table.visibleRect)")
        #expect(Self.toldOthers(open).isEmpty)
        await open.close()
    }

    /// The restored conversation counts as seen once the person clicks in it: from then its rows dwell as any shown
    /// conversation's do, and the receipt for its newest message goes.
    @Test func aClickInTheRestoredConversationCountsItAsSeen() async throws {
        let attending = SuiteAttention(.attended)
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, extra: Self.unread(), attention: .standIn(attending)) { scene, account in
            try await scene.select(Self.newest, of: account.key)
        }
        await open.scene.settle { open.session.shownRoom == Self.newest && !open.window.timeline.displayed.isEmpty }
        await Self.attendLong(open)
        let beforeClick = Self.toldOthers(open)
        let card = open.window.conversationCard.view
        let point = card.convert(NSPoint(x: card.bounds.midX, y: card.bounds.midY), to: nil)
        let windowNumber = try #require(open.window.window).windowNumber
        let click = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1))

        open.window.personActed(click)
        await Self.attendLong(open)
        let told = Self.toldOthers(open)
        await open.close()

        #expect(beforeClick.isEmpty, "\(beforeClick)")
        #expect(told.contains { $0.contains("/receipt/") && $0.contains("$newest-unread") }, "\(told)")
    }

    /// A first launch after signing in on this Mac, or any launch with no conversation remembered, opens none, and a
    /// visit to Home opens none either: nothing reaches the server and both rows stay bold.
    @Test func aLaunchWithNothingRememberedOpensNoneEvenAtHomeAndTellsNobody() async throws {
        let attending = SuiteAttention(.attended)
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, extra: Self.unread(), attention: .standIn(attending))
        await open.scene.settle { open.session.listModel.content.items.count == 2 && open.session.listModel.content.items.allSatisfy { $0.badge != .notCounted } }
        await open.commandsSettled()

        open.window.perform(.home)
        await open.commandsSettled()
        await Self.attendLong(open)
        let shown = open.session.shownRoom
        let told = Self.toldOthers(open)
        let badges = Dictionary(uniqueKeysWithValues: open.session.listModel.content.items.map { ($0.id, $0.badge) })
        await open.close()

        #expect(shown == nil)
        #expect(told.isEmpty, "\(told)")
        #expect(Self.unread(badges[Self.older]) && Self.unread(badges[Self.newest]), "\(badges)")
    }

    /// The first visit of a second account, chosen in the account menu, opens none of its conversations: nothing
    /// reaches the server for its unread conversation and the row stays bold.
    @Test func aSecondAccountsFirstVisitOpensNoneAndTellsNobody() async throws {
        let attending = SuiteAttention(.attended)
        let others = WindowAccountSwitchTests.others
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, extra: Self.unread(), attention: .standIn(attending)) { scene, _ in
            let second = try await scene.signInSecondAccount()
            try await scene.join(others.enumerated().map { SceneRoom(room: $0.element, name: "Other \($0.offset)") }, in: second.key)
            try await scene.sync([.text("$second-unread:fabric.test", in: others[0], body: "For the second account", at: 1_700_000_400_000)], in: second.key)
        }
        await open.commandsSettled()

        try await WindowAccountSwitchTests.choose(AppScene.secondAccount, in: open)
        let session = open.session
        await open.scene.settle { session.listModel.content.items.contains { $0.id == others[0] && $0.badge != .notCounted } }
        await Self.attendLong(open)
        let shown = session.shownRoom
        let told = Self.toldOthers(open)
        let badge = session.listModel.content.items.first { $0.id == others[0] }?.badge
        await open.close()

        #expect(session.surface.key == AppScene.secondAccount)
        #expect(shown == nil, "\(String(describing: shown))")
        #expect(told.isEmpty, "\(told)")
        #expect(Self.unread(badge), "\(String(describing: badge))")
    }
}
