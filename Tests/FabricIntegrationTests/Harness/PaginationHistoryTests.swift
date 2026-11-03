import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation
import Testing

/// `PaginationHistory`, the seeded history the pagination contract tests share (run-17 I-PAGINATION-REPAIR): one server
/// per process started from the machine's seeded database, whose manifest names four distinct rooms with the events
/// the seed wrote, each of them on the server in the order the manifest lists.
@Suite
struct PaginationHistoryTests {
    /// Two callers that ask at once get the same server, and the manifest's four rooms are four rooms: under room
    /// version 12 a room's ID is the hash of its create event, so a seed that created two rooms of the same content in
    /// one millisecond would have written two histories into one room.
    @Test func concurrentCallersShareOneServerWhoseManifestNamesFourDistinctRooms() async throws {
        // Arrange
        let first = Task { try await PaginationHistory.shared() }
        let second = Task { try await PaginationHistory.shared() }

        // Act
        let one = try await first.value
        let other = try await second.value
        let manifest = one.manifest
        let rooms = [manifest.permalink.room, manifest.history.room, manifest.threads.room, manifest.replies.room]

        // Assert
        #expect(one.serverURL == other.serverURL)
        #expect(Set(rooms).count == 4)
        #expect(manifest.permalink.events.count == 80)
        #expect(manifest.history.stateEvents.count == 400)
        #expect(manifest.threads.threads.count == 51)
        #expect(manifest.replies.targets.count == 10)
        #expect(manifest.replies.replies.count == 10)
    }

    /// The permalink room's newest messages on the server, read as the seeded Alice, are the manifest's last events in
    /// its order: the clone the server started from is the database the seed wrote, with the seeded tokens valid.
    @Test func seededAliceReadsThePermalinkRoomsNewestMessagesInTheManifestsOrder() async throws {
        // Arrange
        let history = try await PaginationHistory.shared()
        let room = history.manifest.permalink.room

        // Act
        let response = try await history.request(
            RawAdminRequest(
                method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/messages",
                query: ["dir": "b", "limit": "5", "filter": "{\"types\":[\"m.room.message\"]}"]),
            as: history.manifest.alice
        ).requiring(status: 200..<300, path: "messages")
        let newest = try response.document().root.member("chunk").elements().map { try $0.decode(EventId.self, at: "event_id") }

        // Assert
        #expect(newest == Array(history.manifest.permalink.events.suffix(5).reversed()))
    }
}
