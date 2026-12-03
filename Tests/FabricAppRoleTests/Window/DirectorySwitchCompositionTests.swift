import AppKit
import FabricAPI
@testable import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStrings
import FabricSync
import FabricTestScratchTesting
@testable import FabricUI
import Foundation
import Testing

/// Room Settings' "Visible in the Room Directory" switch in the production window (DESIGN.md 3.18.4, 3.18.11, 3.18.12's
/// `directorySwitchSetsVisibility`, `directorySwitchReadOnlyWithoutAliasPower`, `anUnreadableListingOffersItsOwnRetry`;
/// the requirements audit's item 27): the switch shows what the server answers to `GET /directory/list/room/{roomId}`,
/// a click reached by the sheet window's own hit test sends `PUT` with the other visibility and the switch then shows
/// the server's answer read again; a member below the `m.room.canonical_alias` level sees it read-only and sends
/// nothing; an unreadable listing shows no switch; a refusal puts the switch back and says why under the card with Try
/// Again; a guest is never shown it and no directory request leaves. The switch and Try Again refuse a click that only
/// brings Fabric forward.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DirectorySwitchCompositionTests {
    /// Room 0's listing path.
    static let path = "/_matrix/client/v3/directory/list/room/!room0:fabric.test"
    /// The server's answer for a listed room.
    static let listed = #"{"visibility":"public"}"#
    /// The server's answer for an unlisted room.
    static let unlisted = #"{"visibility":"private"}"#

    /// Power levels with `users` (JSON object text) and `extra` members.
    static func levels(_ users: String, extra: String = "") -> SceneState {
        SceneState(type: "m.room.power_levels", content: #"{"users":\#(users)\#(extra.isEmpty ? "" : "," + extra)}"#)
    }

    /// Opens Room 0's Settings tab and returns it once its window cards are drawn (the Addresses card shows).
    static func openSettings(of open: OpenWindow) async throws -> RoomSettingsTabController {
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        window.openConversationDetails(tab: .settings)
        await open.scene.settle {
            guard let tab = window.details.sheet?.settings as? RoomSettingsTabController else {
                return false
            }
            return Self.card(L10n.roomAdminAddressesTitle(), in: tab) != nil
        }
        let tab = try #require(window.details.sheet?.settings as? RoomSettingsTabController, "the details have no Settings tab")
        window.details.sheetWindow?.layoutIfNeeded()
        return tab
    }

    /// The card titled `title` in `tab`'s window cards.
    static func card(_ title: String, in tab: RoomSettingsTabController) -> SettingsCardView? {
        tab.appendix.flatMap { [$0] + descendants(of: $0) }.compactMap { $0 as? SettingsCardView }.first { $0.accessibilityLabel() == title }
    }

    /// The directory switch of `tab`, if it shows.
    static func box(in tab: RoomSettingsTabController) -> DetailsCheckbox? {
        card(L10n.roomAdminDirectoryTitle(), in: tab).flatMap { descendants(of: $0).compactMap { $0 as? DetailsCheckbox }.first }
    }

    /// The words of every Settings card and of the lines under them, as the tab shows them: a card's footer (its
    /// pending change) stands under the card, not inside it.
    static func settingsWords(in tab: RoomSettingsTabController) -> [String] {
        tab.appendix.flatMap { words(in: $0) }
    }

    /// Every view under `view`.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// The words of the labels under `view`.
    static func words(in view: NSView) -> [String] {
        descendants(of: view).compactMap { ($0 as? NSTextField)?.stringValue }
    }

    /// The visibilities the `PUT`s asked for, in order.
    static func puts(_ open: OpenWindow) -> [String] {
        open.scene.transport.requests(.put, path).map { request in
            if case .object(let object)? = request.json, case .string(let word)? = object["visibility"] {
                return word
            }
            return "?"
        }
    }

    /// An admin sees the switch on, as the server answers; it refuses a click that only brings Fabric forward; a click
    /// reached by the sheet window's hit test, once the switch is scrolled into view (the card sits below the tab's own
    /// cards), sends `PUT {"visibility":"private"}`, and the switch then shows the server's answer read again (off).
    @Test func directorySwitchSetsVisibility() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100}"#)]]) { scene, _ in
            scene.transport.answer(.get, Self.path, status: 200, body: Self.listed)
            scene.transport.answer(.put, Self.path, status: 200, body: "{}")
            scene.transport.answer(.get, Self.path, status: 200, body: Self.unlisted, onceStarted: .put, Self.path)
        }
        let tab = try await Self.openSettings(of: open)
        await open.scene.settle { Self.box(in: tab) != nil }
        let box = try #require(Self.box(in: tab), "no directory switch")
        let sheetWindow = try #require(open.window.details.sheetWindow)
        tab.view.layoutSubtreeIfNeeded()

        // Act
        let shownFirst = box.isOn
        let enabled = box.isEnabled
        let firstClick = (box as NSView).acceptsFirstMouse(for: nil)
        box.scrollToVisible(box.bounds)
        sheetWindow.layoutIfNeeded()
        let hit = sheetWindow.contentView?.hitTest(box.convert(CGPoint(x: box.bounds.midX, y: box.bounds.midY), to: nil))
        (hit as? NSButton)?.performClick(nil)
        await open.scene.settle { !Self.puts(open).isEmpty && open.window.details.directory.pending == nil }
        await open.commandsSettled()
        let shownAfter = Self.box(in: tab)?.isOn
        let puts = Self.puts(open)
        await open.close()

        // Assert
        #expect(shownFirst)
        #expect(enabled)
        #expect(!firstClick, "the switch acted on a click that only brings Fabric forward")
        #expect(hit === box)
        #expect(puts == ["private"])
        #expect(shownAfter == false)
    }

    /// The pending request keeps its confirmed value and remains single even if its details close and reopen.
    @Test func directoryWaitsForOneConfirmedChangeAfterReopening() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100}"#)]]) { scene, _ in
            scene.transport.answer(.get, Self.path, status: 200, body: Self.listed)
            scene.transport.hold(.put, Self.path)
        }
        let tab = try await Self.openSettings(of: open)
        await open.scene.settle { Self.box(in: tab) != nil }
        let box = try #require(Self.box(in: tab))
        let room = try #require(open.rooms.first)
        let pendingText = FormsCopy.changingDirectoryVisibility(false)

        // Act
        box.performClick(nil)
        await open.scene.settle {
            !Self.puts(open).isEmpty && Self.box(in: tab)?.isEnabled == false
                && Self.settingsWords(in: tab).contains(pendingText)
        }
        _ = try #require(Self.card(L10n.roomAdminDirectoryTitle(), in: tab))
        let waiting = (open.window.details.directory.confirmed, open.window.details.directory.pending, Self.settingsWords(in: tab))
        open.window.closeDetails()
        let reopened = try await Self.openSettings(of: open)
        await open.scene.settle { Self.box(in: reopened) != nil }
        let pendingBox = try #require(Self.box(in: reopened))
        let pendingOn = pendingBox.isOn
        let pendingEnabled = pendingBox.isEnabled
        open.window.setDirectoryListing(.unlisted, tab: reopened, room: room)
        let beforeConfirmation = Self.puts(open)
        open.scene.transport.answer(.get, Self.path, status: 200, body: Self.unlisted)
        open.scene.transport.answerOnce(.put, Self.path, status: 200, body: "{}")
        await open.scene.settle { Self.box(in: reopened)?.isOn == false && Self.box(in: reopened)?.isEnabled == true }
        let afterConfirmation = Self.puts(open)
        let confirmed = open.window.details.directory.confirmed
        _ = try #require(Self.card(L10n.roomAdminDirectoryTitle(), in: reopened))
        let progressAfter = Self.settingsWords(in: reopened).contains(pendingText)
        await open.close()

        // Assert
        #expect(waiting.0 == .listed && waiting.1 == .unlisted && waiting.2.contains(pendingText))
        #expect(pendingOn && !pendingEnabled)
        #expect(beforeConfirmation == ["private"] && afterConfirmation == ["private"])
        #expect(confirmed == .unlisted && !progressAfter)
    }

    /// The server takes the `PUT` but still answers that the room is listed: the switch shows the server's answer (on),
    /// not the change it asked for.
    @Test func theSwitchShowsTheServersAnswerNotTheChangeAskedFor() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100}"#)]]) { scene, _ in
            scene.transport.answer(.get, Self.path, status: 200, body: Self.listed)
            scene.transport.answer(.put, Self.path, status: 200, body: "{}")
        }
        let tab = try await Self.openSettings(of: open)
        await open.scene.settle { Self.box(in: tab) != nil }

        // Act
        Self.box(in: tab)?.performClick(nil)
        await open.scene.settle { !Self.puts(open).isEmpty && open.window.details.directory.pending == nil }
        await open.commandsSettled()
        let shown = Self.box(in: tab)?.isOn
        let puts = Self.puts(open)
        await open.close()

        // Assert
        #expect(puts == ["private"])
        #expect(shown == true, "the switch showed the change asked for, not the server's answer")
    }

    /// A member below the `m.room.canonical_alias` level (who may change the topic, so the tab shows) sees the switch
    /// on as the server answers, disabled, with the card's read-only line; a click sends nothing.
    @Test func directorySwitchReadOnlyWithoutAliasPower() async throws {
        // Arrange
        let open = try await OpenWindow.launch(
            rooms: 1, messages: 1,
            state: [0: [Self.levels(#"{"@me:fabric.test":50}"#, extra: #""state_default":50,"events":{"m.room.canonical_alias":100}"#)]]
        ) { scene, _ in
            scene.transport.answer(.get, Self.path, status: 200, body: Self.listed)
        }
        let tab = try await Self.openSettings(of: open)
        await open.scene.settle { Self.box(in: tab) != nil }
        let box = try #require(Self.box(in: tab), "no directory switch")

        // Act
        box.performClick(nil)
        await open.commandsSettled()
        let words = Self.words(in: try #require(Self.card(L10n.roomAdminDirectoryTitle(), in: tab)))
        let puts = Self.puts(open)
        await open.close()

        // Assert
        #expect(box.isOn)
        #expect(!box.isEnabled)
        #expect(words.contains(FormsCopy.onlyAdmins), "\(words)")
        #expect(puts.isEmpty)
    }

    /// An unreadable first response leaves a directory card with one GET retry and keeps the Addresses card available.
    @Test(arguments: [500, 404]) func anUnreadableListingOffersItsOwnRetry(_ status: Int) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100}"#)]]) { scene, _ in
            scene.transport.answer(.get, Self.path, status: status, body: #"{"errcode":"M_UNKNOWN","error":"no"}"#)
        }

        // Act
        let tab = try await Self.openSettings(of: open)
        await open.scene.settle { Self.card(L10n.roomAdminDirectoryTitle(), in: tab) != nil }
        let unavailable = try #require(Self.card(L10n.roomAdminDirectoryTitle(), in: tab))
        let addresses = Self.card(L10n.roomAdminAddressesTitle(), in: tab)
        let words = Self.words(in: unavailable)
        let retry = try #require(Self.descendants(of: unavailable).compactMap { $0 as? NSButton }.first { $0.title == L10n.roomAdminTryAgain() })
        let showedNoUnconfirmedSwitch = Self.box(in: tab) == nil
        let beforeRetry = open.scene.transport.count(.get, Self.path)
        open.scene.transport.answer(.get, Self.path, status: 200, body: Self.listed)
        retry.performClick(nil)
        await open.scene.settle { Self.box(in: tab)?.isOn == true }
        let afterRetry = open.scene.transport.count(.get, Self.path)
        let replacementAddresses = Self.card(L10n.roomAdminAddressesTitle(), in: tab)
        let puts = Self.puts(open)
        await open.close()

        // Assert
        #expect(showedNoUnconfirmedSwitch)
        #expect(words.contains(FormsCopy.listingReadFailed))
        #expect(retry.acceptsFirstMouse(for: nil))
        #expect(afterRetry == beforeRetry + 1)
        #expect(addresses != nil && replacementAddresses === addresses)
        #expect(puts.isEmpty)
    }

    /// The server has not answered the listing read: the window's other cards are drawn (Addresses), without the
    /// switch, and nothing is sent.
    @Test func theOtherCardsDoNotWaitForTheListing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100}"#)]])

        // Act
        let tab = try await Self.openSettings(of: open)
        let addresses = Self.card(L10n.roomAdminAddressesTitle(), in: tab)
        let directory = Self.card(L10n.roomAdminDirectoryTitle(), in: tab)
        let reads = open.scene.transport.requests(.get, Self.path).count
        let puts = Self.puts(open)
        await open.close()

        // Assert
        #expect(addresses != nil, "the cards waited for the server's listing")
        #expect(directory == nil)
        #expect(reads == 1)
        #expect(puts.isEmpty)
    }

    /// Details opened on the Members tab ask the server nothing for the listing (a read nobody looks at would hold the
    /// window's work while the server is silent); choosing the Settings tab reads it, once, and the switch shows.
    @Test func theListingIsReadOnlyOnceTheSettingsTabShows() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100}"#)]]) { scene, _ in
            scene.transport.answer(.get, Self.path, status: 200, body: Self.listed)
        }
        try await open.showRoomWithRows(open.rooms[0])
        open.window.openConversationDetails(tab: .members)
        await open.scene.settle { open.window.details.sheet != nil }
        await open.commandsSettled()
        let readsOnMembers = open.scene.transport.requests(.get, Self.path).count

        // Act
        open.window.details.sheet?.select(.settings)
        let tab = try #require(open.window.details.sheet?.settings as? RoomSettingsTabController)
        await open.scene.settle { Self.box(in: tab) != nil }
        let readsOnSettings = open.scene.transport.requests(.get, Self.path).count
        await open.close()

        // Assert
        #expect(readsOnMembers == 0, "the listing was read while the Members tab showed")
        #expect(readsOnSettings == 1)
    }

    /// The server refuses the change (403 `M_FORBIDDEN`): the switch goes back to the server's answer (on) and the card
    /// says why with Try Again, which refuses a click that only brings Fabric forward and sends the change again.
    @Test func aRefusedChangeGoesBackAndIsSaidWithTryAgain() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100}"#)]]) { scene, _ in
            scene.transport.answer(.get, Self.path, status: 200, body: Self.listed)
            scene.transport.answer(.put, Self.path, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"no"}"#)
        }
        let tab = try await Self.openSettings(of: open)
        await open.scene.settle { Self.box(in: tab) != nil }
        let sentence = RoomAdminCopy.failure(.connection(.refused(.forbidden)))

        // Act
        Self.box(in: tab)?.performClick(nil)
        await open.scene.settle { open.window.details.directory.problem != nil && open.window.details.directory.pending == nil }
        await open.commandsSettled()
        let shown = Self.box(in: tab)?.isOn
        let column = try #require(tab.appendix.first { Self.card(L10n.roomAdminDirectoryTitle(), in: tab)?.isDescendant(of: $0) == true })
        let words = Self.words(in: column)
        let retry = Self.descendants(of: column).compactMap { $0 as? FormButton }.first { $0.title == L10n.roomAdminTryAgain() }
        let retryFirstClick = (retry as NSView?)?.acceptsFirstMouse(for: nil)
        retry?.performClick(nil)
        await open.scene.settle { Self.puts(open).count == 2 }
        let puts = Self.puts(open)
        await open.close()

        // Assert
        #expect(shown == true, "the switch did not go back to the server's answer")
        #expect(words.contains(sentence), "\(words)")
        #expect(retry != nil)
        #expect(retryFirstClick == false)
        #expect(puts == ["private", "private"])
    }
}
