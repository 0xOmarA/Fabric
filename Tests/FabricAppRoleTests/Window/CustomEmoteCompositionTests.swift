import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Custom emoji and the pack list through the production window (DESIGN.md C57, C58; `image_packs.md` "Emote picker
/// suggestions"): the room's packs feed the composer's `:` results, a pack image whose shortcode equals the typed text
/// first, each named by its pack; two packs sharing a shortcode give two rows told apart by `shortcode/pack`; a pack
/// for stickers alone offers no custom emoji. A pack tab's Manage Packs… closes the picker and opens the packs sheet.
///
/// Breakage (recorded 2026-11-16): without the packs handed to the composer's suggestions, typing `:wave` lists the
/// emoji alone and the first expectation fails.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CustomEmoteCompositionTests {
    /// A pack for emoji: `wave` and `wave_hello`.
    nonisolated static let party = #"{"pack":{"display_name":"Party","usage":["emoticon"]},"images":{"wave":{"url":"mxc://fabric.test/wave","body":"a waving cat"},"wave_hello":{"url":"mxc://fabric.test/hello"}}}"#
    /// Another pack sharing the shortcode `wave`.
    nonisolated static let other = #"{"pack":{"display_name":"Other"},"images":{"wave":{"url":"mxc://fabric.test/wave2"}}}"#
    /// A pack for stickers alone.
    nonisolated static let stickers = #"{"pack":{"display_name":"Stickers","usage":["sticker"]},"images":{"wave_sticker":{"url":"mxc://fabric.test/ws"}}}"#

    /// The `:` suggestions of the shown room's composer for `typed`.
    static func suggestions(_ typed: String, in open: OpenWindow) async throws -> [AutocompleteSuggestion] {
        let session = open.session
        let source = ComposerSuggestions(
            room: open.rooms[0], loading: session.surface.memberLoading,
            candidates: MentionCandidates(readers: session.surface.readers, own: open.account.userId), packs: session.surface.imagePacks,
            locale: Locale(identifier: "en_US"))
        let query = try #require(AutocompleteTrigger.query(inLine: ":" + typed, lineStart: 0, position: .first))
        return await source.suggestions(for: query, limit: 50)
    }

    /// The room's emoji pack is offered for `:wave`, the equal shortcode first and named by its pack, before the emoji;
    /// the sticker pack offers nothing.
    @Test func roomPackImagesAreOfferedFirstWhenTheirNameIsEqual() async throws {
        // Arrange
        let open = try await OpenWindow.launch(
            rooms: 1, messages: 1,
            state: [0: [SceneState(type: "m.room.image_pack", content: Self.party, stateKey: "party"), SceneState(type: "m.room.image_pack", content: Self.stickers, stateKey: "stickers")]])
        await open.waitUntilOwned()

        // Act
        let found = try await Self.suggestions("wave", in: open)
        await open.close()

        // Assert
        #expect(found.first?.title == ":wave:")
        #expect(found.first?.detail == "Party")
        #expect(found.first?.insertion == .emote(ImagePackImage(shortcode: "wave", url: try MxcUri("mxc://fabric.test/wave"), body: "a waving cat")))
        #expect(found.first?.leading == .packImage(try MxcUri("mxc://fabric.test/wave")))
        #expect(found.contains { $0.title == ":wave_hello:" })
        #expect(!found.contains { $0.title == ":wave_sticker:" })
        #expect(found.contains { if case .emoji = $0.leading { true } else { false } })
    }

    /// Two packs sharing `wave` give two rows, each with the pack's slug, and neither is chosen for the user.
    @Test func sharedShortcodeGivesTwoRowsToldApartByPack() async throws {
        // Arrange
        let open = try await OpenWindow.launch(
            rooms: 1, messages: 1,
            state: [0: [SceneState(type: "m.room.image_pack", content: Self.party, stateKey: "party"), SceneState(type: "m.room.image_pack", content: Self.other, stateKey: "other")]])
        await open.waitUntilOwned()

        // Act
        let found = try await Self.suggestions("wave", in: open).filter { if case .packImage = $0.leading { true } else { false } }
        await open.close()

        // Assert
        #expect(found.map(\.title).filter { $0.hasPrefix(":wave/") }.sorted() == [":wave/other:", ":wave/party:"])
        #expect(Set(found.compactMap(\.detail)).isSuperset(of: ["Party", "Other"]))
    }

    /// A pack tab's Manage Packs… closes the picker and opens the packs sheet, whose rows are the account's references.
    @Test func managePacksOpensTheSheetFromATab() async throws {
        // Arrange
        let open = try await OpenWindow.launch(
            rooms: 1, messages: 1, state: [0: [SceneState(type: "m.room.image_pack", content: Self.stickers, stateKey: "stickers")]])
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        let picker = try await StickerPickerCompositionTests.openStickers(in: open)
        let menu = try #require(picker.pickerView.tabs.last?.menu)
        let manage = try #require(menu.items.firstIndex { $0.title == "Manage Packs…" })

        // Act
        await open.scene.settled { menu.performActionForItem(at: manage) }
        await open.scene.settle { if case .managePacks? = open.window.form?.kind { true } else { false } }
        let sheet = open.window.form?.window.contentViewController as? ManagePacksViewController
        let pickerOpen = open.window.stickerPicker
        await open.close()

        // Assert
        #expect(pickerOpen == nil)
        #expect(sheet?.title == "Stickers and emoji")
        #expect(sheet?.packs == [])
    }
}
