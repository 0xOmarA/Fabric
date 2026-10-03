import FabricAPI
import FabricCore
import Foundation
import Testing

/// The request bytes under the locales of the `locale` suite (`scripts/test.sh locale` runs every test whose
/// name contains `WireBytes` under `tr_TR`, `ar_EG` and `fa_IR`).
struct LocaleWireBytesTests {
    /// Numbers, booleans and durations reach the query as plain ASCII digits and words, byte for byte what
    /// the `en_US_POSIX` baseline gives, whatever locale the process runs under: the `locale` suite runs
    /// this test under `tr_TR`, `ar_EG` and `fa_IR` (BB-A18, C105).
    @Test func requestsAreLocaleIndependent() throws {
        // Arrange
        let messages = GetRoomEvents(roomId: try RoomId("!r:s"), dir: .b, limit: 1_234_567)
        let sync = Sync(
            since: try SyncToken("s72594_4483_1934"), fullState: true, serverTimeout: .seconds(30), useStateAfter: false,
            profile: .standard)
        let notifications = GetNotifications(from: "٣٢", limit: -5)
        let upload = GetContentAuthed(serverName: try ServerName("example.org"), mediaId: "abc", serverTimeout: .milliseconds(1_500_000))

        // Act
        let targets = [messages.target, sync.target, notifications.target, upload.target]

        // Assert
        #expect(
            targets == [
                "/_matrix/client/v3/rooms/%21r%3As/messages?dir=b&limit=1234567",
                "/_matrix/client/v3/sync?since=s72594_4483_1934&full_state=true&timeout=30000&use_state_after=false",
                "/_matrix/client/v3/notifications?from=%D9%A3%D9%A2&limit=-5",
                "/_matrix/client/v1/media/download/example.org/abc?timeout_ms=1500000",
            ])
        #expect(targets.allSatisfy { $0.utf8.allSatisfy { $0 < 0x80 } })
    }
}
