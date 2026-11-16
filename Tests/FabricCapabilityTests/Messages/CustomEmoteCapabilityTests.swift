import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Custom emoji through the app as it ships (DESIGN.md C58, `image_packs.md` "Sending custom emotes"): Bob, a nio
/// client, defines an emoji pack in the room he shares with Alice; Alice types `:wav` in the message box, chooses the
/// pack's `wave` row and sends. Bob's nio receives one `m.room.message` whose `formatted_body` carries `<img
/// data-mx-emoticon>` with the pack image's `mxc` URI, alt text and shortcode, and whose `body` reads `:wave:` for a client
/// without packs, on tuwunel and on Synapse.
///
/// Breakage (recorded 2026-11-16): without the room's packs in the composer's suggestions, the `:wav` list holds no
/// `:wave:` row and the test stops at "the pack's row in the colon list".
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CustomEmoteCapabilityTests {
    /// The pack image's content URI.
    static let source = "mxc:" + "//example.org/wave"

    /// The pack Bob defines.
    static let pack: JSONValue = [
        "pack": ["display_name": "Party", "usage": ["emoticon"]],
        "images": ["wave": ["url": "mxc://example.org/wave", "body": "a waving cat"]],
    ]

    /// Alice's chosen custom emoji reaches Bob's nio as an emote image with the shortcode in the plain body.
    @Test(arguments: HomeserverKind.allCases) func chosenCustomEmojiReachesNioAsAnEmoteImage(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Party", members: [alice])
            try await scenario.server.setState("m.room.image_pack", stateKey: "party", content: Self.pack, in: room, as: bob.account)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let packs = try app.session.surface.imagePacks
            try await app.settle("the room's pack in the store", untilAsync: {
                ((try? await packs.available(in: room).packs) ?? []).contains { $0.images.contains { $0.shortcode == "wave" } }
            })
            guard let composer = try app.window.pane.composer else {
                throw CapabilityFailure.noComposer
            }

            // Act
            try await app.type(":wav")
            try await app.settle("the pack's row in the colon list") { composer.suggestions.contains { $0.title == ":wave:" } }
            let row = composer.suggestions.firstIndex { $0.title == ":wave:" }
            await app.act { composer.autocompletePopup.onChoose(row ?? 0) }
            try await app.type("hi")
            await app.pressReturn(in: composer)
            try await app.settle("Bob's nio received the message", untilAsync: {
                (try? await bob.roomEvents(in: room).contains { $0.sender == alice.userID && $0.type == "m.room.message" }) == true
            })

            // Assert
            let received = try await bob.roomEvents(in: room).filter { $0.sender == alice.userID && $0.type == "m.room.message" }
            #expect(received.count == 1)
            #expect(received.map(\.content["body"]) == [":wave: hi"])
            let html = received.first?.content["formatted_body"] ?? ""
            #expect(html.contains(#"<img data-mx-emoticon src="\#(Self.source)" alt="a waving cat" title="wave" height="32">"#), "\(html)")
        }
    }
}
