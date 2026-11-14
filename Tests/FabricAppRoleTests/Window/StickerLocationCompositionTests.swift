import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Stickers and one-off locations through the production composition (R083, R084; `stickers.md`, `image_packs.md`
/// "Sending stickers", `m.room.message$m.location.yaml`): the session's senders record an `m.sticker` of kind `sticker`
/// answering the message being replied to, and an `m.location` whose `geo_uri` is the injected source's fix; a refused
/// permission records nothing. The location source is the scene's fixed one, so no permission prompt is shown.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct StickerLocationCompositionTests {
    /// The room.
    nonisolated static let room = try! RoomId("!room0:fabric.test")
    /// Alice's message in it.
    nonisolated static let message = try! EventId("$m0-0:fabric.test")
    /// The fix the scene's source reports.
    nonisolated static let fix = LocationFix(latitude: 51.500_7, longitude: -0.124_6, altitude: .unknown, accuracy: 35)

    /// Launches over the room with Alice's message, the process reading positions from `location`.
    static func launch(location: any LocationSource) async throws -> OpenWindow {
        let scene = try AppScene(location: location)
        let account = try await scene.signIn()
        try await scene.join([SceneRoom(room: room, name: "Room 0")], in: account.key)
        try await scene.sync([.text(message.rawValue, in: room, body: "message 0", at: 1_700_000_100_000)], in: account.key)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        return OpenWindow(scene: scene, composition: composition, run: run, account: account, rooms: [room])
    }

    /// A pack image sent while replying is recorded as a sticker of kind `sticker`, never a text message, with the
    /// image's body and url and the reply relation.
    @Test func stickerSentWhileReplyingIsAStickerAnsweringTheMessage() async throws {
        // Arrange
        let open = try await Self.launch(location: FixedLocationSource(.refused(.restricted)))
        let image = ImagePackImage(shortcode: "wave", url: try MxcUri("mxc://fabric.test/wave"), body: "Waving hand")

        // Act
        let outcome = await open.session.stickerSends.send(image, in: Self.room, placement: .reply(to: Self.message, .main))
        let sent = await ThreadComposerCompositionTests.outgoing(in: open, room: Self.room) { $0.kind == .sticker }
        let texts = try await open.session.surface.echoes.echoes(in: Self.room).filter { $0.kind == .message }
        await open.close()

        // Assert
        #expect(outcome == .sent)
        #expect(sent?.content["body"] == "Waving hand")
        #expect(sent?.content["url"] == "mxc://fabric.test/wave")
        #expect(ThreadComposerCompositionTests.relation(of: sent) == ["m.in_reply_to": ["event_id": .string(Self.message.rawValue)]])
        #expect(texts.isEmpty)
    }

    /// Location sends the injected source's fix as an `m.location` of kind `location`, its accuracy as `u=`.
    @Test func locationFromTheInjectedSourceIsSentAsAGeoURI() async throws {
        // Arrange
        let open = try await Self.launch(location: FixedLocationSource(.fix(Self.fix)))

        // Act
        let outcome = await open.session.locationSends.send(in: Self.room, placement: .main)
        let sent = await ThreadComposerCompositionTests.outgoing(in: open, room: Self.room) { $0.kind == .location }
        await open.close()

        // Assert
        #expect(outcome == .sent)
        #expect(sent?.content["msgtype"] == "m.location")
        #expect(sent?.content["geo_uri"] == "geo:51.5007,-0.1246;u=35")
        guard case .string(let body)? = sent?.content["body"] else {
            Issue.record("the location has no body")
            return
        }
        #expect(body.contains("51.5007, -0.1246"))
    }

    /// The Location sheet's two steps: the fix is read first and nothing is recorded; the confirmed send carries the
    /// user's description as its `body`, and a description of spaces alone falls back to the coordinates.
    @Test func locationIsReadFirstAndSentWithTheDescription() async throws {
        // Arrange
        let open = try await Self.launch(location: FixedLocationSource(.fix(Self.fix)))

        // Act
        let reading = await open.session.locationSends.fix()
        let beforeSend = try await open.session.surface.echoes.echoes(in: Self.room)
        let described = await open.session.locationSends.send(Self.fix, description: "  Meeting point ", in: Self.room, placement: .main)
        let first = await ThreadComposerCompositionTests.outgoing(in: open, room: Self.room) { $0.kind == .location }
        let blank = await open.session.locationSends.send(Self.fix, description: "   ", in: Self.room, placement: .main)
        let all = try await open.session.surface.echoes.echoes(in: Self.room).filter { $0.kind == .location }
        await open.close()

        // Assert
        #expect(reading == .fix(Self.fix))
        #expect(beforeSend.isEmpty)
        #expect(described == .sent)
        #expect(blank == .sent)
        #expect(first?.content["body"] == "Meeting point")
        #expect(all.count == 2)
        #expect(all.contains { $0.content["body"] == "Location (51.5007, -0.1246)" })
    }

    /// A refused location permission sends nothing and says why.
    @Test func refusedLocationSendsNothing() async throws {
        // Arrange
        let open = try await Self.launch(location: FixedLocationSource(.refused(.denied)))

        // Act
        let outcome = await open.session.locationSends.send(in: Self.room, placement: .main)
        let recorded = try await open.session.surface.echoes.echoes(in: Self.room)
        await open.close()

        // Assert
        #expect(outcome == .locationRefused(.denied))
        #expect(recorded.isEmpty)
    }
}
