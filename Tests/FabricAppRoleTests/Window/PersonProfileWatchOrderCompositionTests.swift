import AppKit
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricRuntime
import FabricTestTime
import FabricTestScratchTesting
import Foundation
import Testing

/// An open person page shows only the newest read of the person's profile (the once-and-order audit's T-3): the app's
/// activation reads their profile, a change of their member event reads it again, and the older read, ending last, showed
/// the time zone it read before the person changed it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PersonProfileWatchOrderCompositionTests {
    /// Alice's profile on the server.
    static let path = "/_matrix/client/v3/profile/@alice:fabric.test"

    /// The activation's read is held after the server answered Europe/Paris; Alice then moves to Asia/Tokyo and renames
    /// herself, and the member change's read shows Tokyo; released, the activation's read shows nothing: Tokyo stays. The
    /// clock first passes the activation spacing in steps under the requests' 30-second deadline.
    @Test func anOlderReadThatEndsLastDoesNotShowItsTimeZone() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.recordFacts(versions: ["v1.16"], capabilities: #"{"capabilities":{}}"#, of: account.key)
            scene.transport.answer(.get, Self.path, status: 200, body: #"{"displayname":"Alice","m.tz":"Europe/Paris"}"#)
        }
        await open.waitUntilOwned()
        let room = try RoomId("!room0:fabric.test")
        var shown: [SharedTimeZone] = []
        let watch = PersonProfileWatch(of: AppScene.alice, in: room, session: open.session) { _, profile in
            shown.append(profile.timeZone)
        }
        let gate = HeldGate()
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        var heldEnded = false
        watch.profileRead = { number in
            guard number == 1 else {
                return
            }
            await gate.pass()
            heldEnded = true
        }
        for _ in 0..<16 {
            await open.scene.time.advance(by: .seconds(20))
            _ = await open.scene.rest()
        }
        watch.activated()
        await open.scene.settle { gate.waiting == 1 }
        let tokyo = SharedTimeZone(profileValue: "Asia/Tokyo")

        // Act
        open.scene.transport.answer(.get, Self.path, status: 200, body: #"{"displayname":"Alice B","m.tz":"Asia/Tokyo"}"#)
        let renamed = #"{"type":"m.room.member","state_key":"@alice:fabric.test","sender":"@alice:fabric.test","event_id":"$alice2:fabric.test","origin_server_ts":1700000400000,"content":{"membership":"join","displayname":"Alice B"}}"#
        open.scene.transport.answerOnce(
            .get, "/_matrix/client/v3/sync", status: 200,
            body: #"{"next_batch":"s-alice-renamed","rooms":{"join":{"!room0:fabric.test":{"timeline":{"events":[\#(renamed)],"limited":false}}}}}"#)
        await open.scene.settle { shown.last == tokyo }
        let newer = shown.last
        gate.release()
        await open.scene.settle { heldEnded }
        _ = await open.scene.rest()
        let after = shown.last
        withExtendedLifetime(watch) {}
        await open.close()

        // Assert
        #expect(newer == tokyo)
        #expect(after == tokyo, "the older read showed the time zone it read before the change: \(shown)")
    }
}
