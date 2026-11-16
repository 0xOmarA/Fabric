import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// Room Settings › Moderation's Banned People in the production window (DESIGN.md 3.18.8, 3.18.11, 3.18.12; the
/// requirements audit's item 12): the Settings tab lists each banned person with the ban's reason and who banned them,
/// reads each row to VoiceOver as one sentence with an Unban action, and offers Unban (its button, its right-click menu
/// and its VoiceOver action, which all press the one button) only where the room's rules let the account lift that ban.
/// Unban asks nothing and goes through the window's one moderation path, which records the unban on the room's lane and
/// says the server's refusal. A moderator who may change no setting but reaches the kick and ban levels gets the tab.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct BannedPeopleCompositionTests {
    /// Bob, banned in the scenes below.
    static let bob = try! UserId("@bob:fabric.test")
    /// Carol, banned in the scenes below.
    static let carol = try! UserId("@carol:fabric.test")
    /// The unban request's path in Room 0.
    static let unbanPath = "/_matrix/client/v3/rooms/!room0:fabric.test/unban"

    /// Power levels with `users` (JSON object text) and `extra` members (JSON members text, or nothing).
    static func levels(_ users: String, extra: String = "") -> SceneState {
        SceneState(type: "m.room.power_levels", content: #"{"users":\#(users)\#(extra.isEmpty ? "" : "," + extra)}"#)
    }

    /// Alice's ban of `user`, with `reason` when one is given and the display name `name`.
    static func ban(_ user: UserId, name: String, reason: String?) -> SceneState {
        let stated = reason.map { #","reason":"\#($0)""# } ?? ""
        return SceneState(
            type: "m.room.member", content: #"{"membership":"ban","displayname":"\#(name)"\#(stated)}"#, sender: AppScene.alice, stateKey: user.rawValue)
    }

    /// Opens Room 0's details on the Settings tab and returns it once its Banned People card shows.
    static func openSettings(of open: OpenWindow) async throws -> RoomSettingsTabController {
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        window.openConversationDetails(tab: .settings)
        await open.scene.settle {
            guard let tab = window.details.sheet?.settings as? RoomSettingsTabController else {
                return false
            }
            return Self.card(in: tab) != nil
        }
        let tab = try #require(window.details.sheet?.settings as? RoomSettingsTabController, "the details have no Settings tab")
        window.details.sheetWindow?.layoutIfNeeded()
        tab.view.layoutSubtreeIfNeeded()
        return tab
    }

    /// The Banned People card of `tab`, if it shows.
    static func card(in tab: RoomSettingsTabController) -> SettingsCardView? {
        tab.appendix.flatMap { [$0] + descendants(of: $0) }.compactMap { $0 as? SettingsCardView }.first {
            $0.accessibilityLabel() == L10n.roomAdminBannedTitle()
        }
    }

    /// The person rows of `card`, in order.
    static func rows(of card: SettingsCardView) -> [SettingsPersonRowView] {
        descendants(of: card).compactMap { $0 as? SettingsPersonRowView }
    }

    /// A right mouse-down, which a row's `menu(for:)` answers.
    static func rightClick() -> NSEvent {
        NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            ?? NSEvent()
    }

    /// Every view under `view`.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// The words under `view`'s labels, in order, without the marks that isolate a name's direction.
    static func words(in view: NSView) -> [String] {
        descendants(of: view).compactMap { ($0 as? NSTextField)?.stringValue }.map(plain)
    }

    /// `text` without the first-strong and pop isolates (U+2068, U+2069) that set a name's direction apart.
    static func plain(_ text: String) -> String {
        text.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
    }

    /// An admin sees Bob's ban with its reason and Carol's without one, each row read as one sentence with an Unban
    /// action and offering Unban in its right-click menu; Unban's button refuses a click that only brings Fabric
    /// forward; a click on Bob's Unban, reached by the sheet window's own hit test, records the unban of Bob with no
    /// reason and asks nothing.
    @Test func anAdminSeesEachBanWithItsReasonAndLiftsOneWithoutAQuestion() async throws {
        // Arrange
        let open = try await OpenWindow.launch(
            rooms: 1, messages: 1,
            state: [
                0: [
                    Self.levels(#"{"@me:fabric.test":100,"@alice:fabric.test":100}"#), Self.ban(Self.bob, name: "Bob Stone", reason: "spam"),
                    Self.ban(Self.carol, name: "Carol Diaz", reason: nil),
                ]
            ]) { scene, _ in
            scene.transport.answer(.post, Self.unbanPath, status: 200, body: "{}")
        }
        let tab = try await Self.openSettings(of: open)
        let card = try #require(Self.card(in: tab))
        let rows = Self.rows(of: card)
        let sheetWindow = try #require(open.window.details.sheetWindow)

        // Act
        let spoken = rows.map { Self.plain($0.accessibilityLabel() ?? "") }
        let shownWords = Self.words(in: card)
        let menus = rows.map { $0.menu(for: Self.rightClick()) ?? NSMenu() }.map { $0.items.map(\.title) }
        let actions = rows.map { ($0.accessibilityCustomActions() ?? []).map(\.name) }
        let bobs = try #require(rows.first { $0.user == Self.bob.rawValue }, "\(spoken)")
        let button = try #require(bobs.button)
        let firstClick = button.acceptsFirstMouse(for: nil)
        // The card sits below the tab's own cards: the row scrolls into view first, as a person scrolls to it.
        button.scrollToVisible(button.bounds)
        sheetWindow.layoutIfNeeded()
        let hit = sheetWindow.contentView?.hitTest(button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil))
        (hit as? NSButton)?.performClick(nil)
        await open.scene.settle { !open.scene.transport.requests(.post, Self.unbanPath).isEmpty }
        let memberships = try await open.recordedPayloads(of: MembershipKind.self)
        let questions = open.scene.prompts.confirmations.count
        await open.close()

        // Assert
        #expect(rows.count == 2, "\(spoken)")
        let bobSpoken = spoken.first { $0.hasPrefix("Bob Stone") } ?? ""
        let carolSpoken = spoken.first { $0.hasPrefix("Carol Diaz") } ?? ""
        #expect(bobSpoken.hasPrefix("Bob Stone, banned by ") && bobSpoken.hasSuffix(", reason: spam"), "\(bobSpoken)")
        #expect(carolSpoken.hasPrefix("Carol Diaz, banned by ") && !carolSpoken.contains("reason"), "\(carolSpoken)")
        #expect(shownWords.contains("spam"), "\(shownWords)")
        #expect(shownWords.filter { $0.hasPrefix("Banned by ") }.count == 2, "\(shownWords)")
        #expect(menus == [["Unban"], ["Unban"]])
        #expect(actions == [["Unban"], ["Unban"]])
        #expect(!firstClick, "Unban acted on a click that only brings Fabric forward")
        #expect(hit === button)
        #expect(memberships.map(\.action) == [.unban(Self.bob)])
        #expect(memberships.map(\.reason) == [.none])
        #expect(questions == 0, "Unban asked a question")
    }

    /// A moderator (50) who may change no setting (every state event needs 100) but reaches the kick and ban levels gets
    /// the Settings tab for Banned People; Carol (0) is offered Unban, Bob (100, above the moderator) is not, and his row
    /// has no menu and no VoiceOver action.
    @Test func aModeratorIsOfferedUnbanOnlyBelowTheirOwnPower() async throws {
        // Arrange
        let open = try await OpenWindow.launch(
            rooms: 1, messages: 1,
            state: [
                0: [
                    Self.levels(#"{"@me:fabric.test":50,"@alice:fabric.test":100,"@bob:fabric.test":100}"#, extra: #""state_default":100,"events_default":0,"kick":50,"ban":50"#),
                    Self.ban(Self.bob, name: "Bob Stone", reason: nil), Self.ban(Self.carol, name: "Carol Diaz", reason: nil),
                ]
            ])

        // Act
        let tab = try await Self.openSettings(of: open)
        let rows = Self.rows(of: try #require(Self.card(in: tab)))
        let spoken = rows.map { $0.accessibilityLabel() ?? "" }
        let bobs = try #require(rows.first { $0.user == Self.bob.rawValue }, "\(spoken)")
        let carols = try #require(rows.first { $0.user == Self.carol.rawValue }, "\(spoken)")
        let bobsMenu = bobs.menu(for: Self.rightClick())
        let bobsActions = bobs.accessibilityCustomActions() ?? []
        let carolsButton = carols.button?.title
        await open.close()

        // Assert
        #expect(bobs.button == nil, "Unban offered on a person above the moderator")
        #expect(bobsMenu == nil)
        #expect(bobsActions.isEmpty)
        #expect(carolsButton == "Unban")
    }

    /// A room with no bans: the card reads "No one is banned." and offers no Unban.
    @Test func aRoomWithoutBansSaysSo() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100}"#)]])

        // Act
        let tab = try await Self.openSettings(of: open)
        let card = try #require(Self.card(in: tab))
        let words = Self.words(in: card)
        let rows = Self.rows(of: card)
        await open.close()

        // Assert
        #expect(words.contains(L10n.roomAdminNoOneBanned()), "\(words)")
        #expect(rows.isEmpty)
    }

    /// The server refuses Bob's unban (403 `M_FORBIDDEN`, and his membership read back is still `ban`): the window says
    /// so once the server answered, and the refused unban leaves the room's lane.
    @Test func anUnbanTheServerRefusesIsSaid() async throws {
        // Arrange
        let open = try await OpenWindow.launch(
            rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100}"#), Self.ban(Self.bob, name: "Bob Stone", reason: nil)]]
        ) { scene, _ in
            scene.transport.answer(.post, Self.unbanPath, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"no"}"#)
            // After a refusal the app reads Bob's membership back; it is still a ban, so the refusal stands.
            scene.transport.answer(.get, "/_matrix/client/v3/rooms/!room0:fabric.test/state/m.room.member/@bob:fabric.test", status: 200, body: #"{"membership":"ban"}"#)
        }
        let tab = try await Self.openSettings(of: open)
        let card = try #require(Self.card(in: tab))
        let row = try #require(Self.rows(of: card).first)
        let button = try #require(row.button, "\(row.accessibilityLabel() ?? "")")

        // Act
        button.performClick(nil)
        await open.scene.settle { !open.scene.prompts.informations.isEmpty }
        let said = open.scene.prompts.informations
        // A failed intent's state is 5 (`IntentState.failed`); a dismissed one is no longer failed.
        let states = try await open.scene.waitForIntentStates(MembershipKind.id.rawValue, of: open.account.key, feed: open.session.surface.feed) {
            !$0.contains(5)
        }
        await open.close()

        // Assert
        #expect(said == [RoomAdminCopy.failure(.connection(.refused(.forbidden)))], "\(said)")
        #expect(!states.contains(5), "the refused unban stayed failed on the room's lane: \(states)")
    }
}
