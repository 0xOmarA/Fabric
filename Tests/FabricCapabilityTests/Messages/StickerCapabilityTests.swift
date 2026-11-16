import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Sending a sticker through the app as it ships (DESIGN.md C57, `stickers.md`, `image_packs.md` "Sending stickers"):
/// Bob, a nio client, defines an image pack in the room he shares with Alice; Alice opens Add menu › Stickers, the
/// picker lists the pack, and nothing reaches the server until she clicks a sticker. Bob's nio then receives one
/// `m.sticker` from her with the image's body, info and url, on tuwunel and on Synapse. In an encrypted room the server
/// holds only `m.room.encrypted` from her and nio decrypts the sticker. Stickers is offered only where the room's power
/// levels let her send the event the server checks.
///
/// Breakage (recorded 2026-11-16): without the window's sticker picker the Add menu has no Stickers, and every test
/// stops at "the Add menu's Stickers".
@MainActor
@Suite(.serialized, .scratchDirectory)
struct StickerCapabilityTests {
    /// The pack Bob defines: a sticker with a body and info, and one without.
    static let pack: JSONValue = [
        "pack": ["display_name": "Party", "usage": ["sticker"]],
        "images": [
            "wave": ["url": "mxc://example.org/wave", "body": "Waving hand", "info": ["w": 256, "h": 256, "mimetype": "image/png"]],
            "cat": ["url": "mxc://example.org/cat"],
        ],
    ]

    /// Alice's sticker reaches Bob's nio as one `m.sticker` with the image's body, info and url, and tuwunel or Synapse
    /// holds it; nothing was sent while the picker was only open.
    @Test(arguments: HomeserverKind.allCases) func stickerFromThePickerReachesNio(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Party", members: [alice])
            try await scenario.server.setState("m.room.image_pack", stateKey: "party", content: Self.pack, in: room, as: bob.account)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            let picker = try await app.openStickers(in: room, expecting: 2)
            let whileOpen = try await scenario.server.history(of: room, as: bob.account).filter { $0.sender == alice.userID && $0.type != "m.room.member" }
            try await app.click(sticker: "wave", in: picker)
            try await app.settle("Bob's nio received the sticker", untilAsync: {
                (try? await bob.roomEvents(in: room).contains { $0.sender == alice.userID && $0.type == "m.sticker" }) == true
            })

            // Assert
            let atNio = try await bob.roomEvents(in: room).filter { $0.sender == alice.userID && $0.type == "m.sticker" }
            let atServer = try await scenario.server.history(of: room, as: bob.account).filter { $0.sender == alice.userID && $0.type != "m.room.member" }
            #expect(whileOpen.isEmpty)
            #expect(atNio.count == 1)
            #expect(atNio.map(\.content["body"]) == ["Waving hand"])
            #expect(atNio.map(\.content["url"]) == ["mxc://example.org/wave"])
            #expect(atNio.map(\.content["info.mimetype"]) == ["image/png"])
            #expect(atServer.map(\.type) == ["m.sticker"])
            #expect(app.prompts.informations.isEmpty)
        }
    }

    /// In an encrypted room the server holds only Alice's `m.room.encrypted`, and Bob's nio decrypts it as the sticker.
    @Test func stickerInAnEncryptedRoomTravelsEncrypted() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.crossSigningExtensions)
            try await bob.crossSignOwnDevice()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Party", encryption: .encrypted, members: [alice])
            try await scenario.server.setState("m.room.image_pack", stateKey: "party", content: Self.pack, in: room, as: bob.account)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settleKeys(of: alice, knownTo: bob)
            try await app.open(room)

            // Act
            let picker = try await app.openStickers(in: room, expecting: 2)
            let footer = picker.pickerView.encryptionLine.accessibilityLabel()
            try await app.click(sticker: "cat", in: picker)
            try await app.settle("Bob's nio decrypted the sticker", untilAsync: {
                (try? await bob.roomEvents(in: room).contains { $0.sender == alice.userID && $0.type == "m.sticker" }) == true
            })

            // Assert
            let atServer = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.sender == alice.userID && $0.type != "m.room.member" }
            let atNio = try await bob.roomEvents(in: room).filter { $0.sender == alice.userID && $0.type == "m.sticker" }
            #expect(footer == "Stickers aren't encrypted, so your server can see them.")
            #expect(atServer.map(\.type) == ["m.room.encrypted"])
            #expect(atNio.map(\.decrypted) == [true])
            #expect(atNio.map(\.event) == atServer.map(\.event))
            #expect(atNio.map(\.content["body"]) == ["cat"])
            #expect(atNio.map(\.content["url"]) == ["mxc://example.org/cat"])
        }
    }

    /// Where the room's power levels refuse Alice's `m.sticker`, the Add menu has no Stickers once her app read them; in
    /// an encrypted room the server checks only `m.room.encrypted`, so the same level on `m.sticker` leaves Stickers in.
    @Test func stickersAreOfferedOnlyWhereTheRoomTakesTheEventOnTheWire() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let refused = try await bob.createRoom(named: "No stickers", members: [alice])
            let encrypted = try await bob.createRoom(named: "Sealed", encryption: .encrypted, members: [alice])
            try await scenario.server.setEventLevel(of: "m.sticker", to: 100, in: refused, as: bob.account)
            try await scenario.server.setEventLevel(of: "m.sticker", to: 100, in: encrypted, as: bob.account)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let surface = try app.window.pane.composerSurface

            // Act
            try await app.open(refused)
            try await app.settle("the refusing room's levels read") { !surface.addMenu().items.map(\.title).contains("Stickers") }
            let inRefused = surface.addMenu().items.map(\.title)
            try await app.open(encrypted)
            try await app.settle("the encrypted room's rules read") {
                guard let composer = try? app.window.pane.composer else {
                    return false
                }
                return composer.model.room == encrypted && composer.model.roomEncryption == .encrypted
            }
            let inEncrypted = surface.addMenu().items.map(\.title)

            // Assert
            #expect(!inRefused.contains("Stickers"))
            #expect(inRefused.contains("Files…"))
            #expect(inEncrypted.contains("Stickers"))
        }
    }
}

extension CapabilityApp {
    /// Waits until the store offers `count` stickers in `room`, then chooses Add menu › Stickers in the shown composer
    /// (the menu the + carries) and returns the open picker.
    func openStickers(in room: RoomId, expecting count: Int) async throws -> StickerPickerController {
        let packs = try session.surface.imagePacks
        try await settle("the room's pack in the store", untilAsync: {
            let available = (try? await packs.available(in: room).packs) ?? []
            return available.filter { $0.offers(.sticker) }.reduce(0) { $0 + $1.images.count } == count
        })
        let surface = try window.pane.composerSurface
        guard let menu = surface.plusButton.menu else {
            throw CapabilityFailure.noForm("the menu the composer's + carries")
        }
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        guard let index = menu.items.firstIndex(where: { $0.title == "Stickers" }) else {
            throw CapabilityFailure.noForm("the Add menu's Stickers (\(menu.items.map(\.title)))")
        }
        await act { menu.performActionForItem(at: index) }
        let window = try window
        try await settle("the sticker picker") { window.stickerPicker?.pickerView.grid.cells.isEmpty == false }
        guard let picker = window.stickerPicker else {
            throw CapabilityFailure.noForm("the sticker picker")
        }
        return picker
    }

    /// Clicks the sticker `shortcode` in `picker`.
    func click(sticker shortcode: String, in picker: StickerPickerController) async throws {
        let shelf = picker.pickerView.content.shelf
        guard let tab = shelf.packs.firstIndex(where: { $0.images.contains { $0.shortcode == shortcode } }) else {
            throw CapabilityFailure.noForm("the sticker \(shortcode)")
        }
        picker.pickerView.show(.pack(tab))
        guard let cell = picker.pickerView.grid.cells.first(where: { $0.sticker.image.shortcode == shortcode }) else {
            throw CapabilityFailure.noForm("the sticker \(shortcode)'s cell")
        }
        await act { cell.performClick(nil) }
    }
}
