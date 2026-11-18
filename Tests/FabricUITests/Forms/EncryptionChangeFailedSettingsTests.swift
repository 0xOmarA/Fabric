import AppKit
import FabricCore
import FabricPresentation
import FabricStrings
import FabricSync
import FabricTestTime
import Testing

@testable import FabricUI

/// Room Settings when this account's change turning encryption on failed at the server (DC 9.4; DESIGN 3.18.6): the
/// Encryption row says "Couldn't turn on encryption." with Try Again and Keep Unencrypted, and each sends only its own
/// choice; a room whose change did not fail shows neither.
@MainActor
struct EncryptionChangeFailedSettingsTests {
    /// The room.
    nonisolated private static let room = try! RoomId("!held:example.org")
    /// Settings of a room whose change failed.
    nonisolated private static let failed = RoomSettings(
        name: "Plans", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed, encryptionChangeFailed: true)

    /// The row and both choices are drawn for a failed change, and not for an unencrypted room without one.
    @Test func aFailedChangeIsSaidWithItsTwoChoices() {
        // Arrange
        let failedTab = Self.tab(Self.failed, editor: ScriptedRoomGateways())
        let plainTab = Self.tab(Self.failed.with(encryptionChangeFailed: false), editor: ScriptedRoomGateways())

        // Act
        let failedWords = Self.words(in: failedTab.view)
        let plainWords = Self.words(in: plainTab.view)

        // Assert
        #expect(failedWords.contains(L10n.encryptionChangeFailed()))
        #expect(failedWords.contains(L10n.encryptionChangeFailedLine()))
        #expect(Self.links(in: failedTab.view).contains(L10n.encryptionChangeTryAgain()))
        #expect(Self.links(in: failedTab.view).contains(L10n.encryptionChangeKeepUnencrypted()))
        #expect(!Self.links(in: failedTab.view).contains(FormsCopy.turnOnEncryption))
        #expect(!plainWords.contains(L10n.encryptionChangeFailed()))
        #expect(!Self.links(in: plainTab.view).contains(L10n.encryptionChangeKeepUnencrypted()))
    }

    /// Try Again sends the change again; Keep Unencrypted sends only its own choice.
    @Test(arguments: [true, false]) func eachChoiceSendsOnlyItself(_ tryAgain: Bool) async throws {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let tab = Self.tab(Self.failed, editor: gateways)
        let title = tryAgain ? L10n.encryptionChangeTryAgain() : L10n.encryptionChangeKeepUnencrypted()
        let button = try #require(Self.descendants(of: tab.view).compactMap { $0 as? LinkButton }.first { $0.title == title })

        // Act
        button.performClick(nil)
        await tab.model.settled()

        // Assert
        let change: RoomSettingChange = tryAgain ? .retryEncryptionChange : .keepUnencrypted
        #expect(gateways.asked == ["apply \(change)"])
    }

    /// A Settings tab over `settings`.
    private static func tab(_ settings: RoomSettings, editor: ScriptedRoomGateways) -> RoomSettingsTabController {
        let tab = RoomSettingsTabController(model: RoomSettingsModel(room: room, settings: settings, editor: editor, time: ManualTimeSource().timeSource))
        _ = tab.view
        tab.view.layoutSubtreeIfNeeded()
        return tab
    }

    /// Every view under `root`.
    private static func descendants(of root: NSView) -> [NSView] {
        root.subviews + root.subviews.flatMap { descendants(of: $0) }
    }

    /// The titles of the tab's link buttons.
    private static func links(in root: NSView) -> [String] {
        descendants(of: root).compactMap { ($0 as? LinkButton)?.title }
    }

    /// The words of the text fields under `root`.
    private static func words(in root: NSView) -> [String] {
        descendants(of: root).compactMap { ($0 as? NSTextField)?.stringValue }
    }
}
