import FabricAPI
import FabricCore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// What tuwunel lets someone outside a public room read (owner 2026-11-22, question 5): the directory names the rooms
/// whose history anyone may read; such a room's whole history pages to its first event without joining; a public room
/// with the usual history setting refuses; and the reading leaves no trace another person sees.
@Suite(.scratchDirectory)
struct PublicHistoryIntegrationTests {
    /// Bob, who is in neither room, finds the world-readable room in the directory and not the other, pages all 25
    /// messages of the world-readable one in pages of 10 down to the room's creation event, and is refused by the room
    /// with the public preset's history setting; afterwards Alice's member list of the room still holds only Alice.
    @Test
    func anOutsiderReadsAWorldReadableRoomToItsBeginningAndNothingElse() async throws {
        try await DirectoryScenario.with(use: .outsiderReadsWorldReadableRoom) { scenario in
            // Arrange
            let open = try await scenario.createPublicRoom(name: "Open History", worldReadable: true)
            let closed = try await scenario.createPublicRoom(name: "Members Only")
            for index in 1...25 {
                try await scenario.say("open \(index)", in: open, as: scenario.alice)
            }
            try await scenario.say("not for outsiders", in: closed, as: scenario.alice)

            // Act
            let listed = try await scenario.bobReader.worldReadableRooms().map(\.id)
            var events: [ReceivedEvent] = []
            var from: PaginationToken?
            var pages = 0
            repeat {
                let page = try await scenario.bobReader.outsiderHistory(open, from: from, limit: 10)
                events += page.events
                from = page.older
                pages += 1
            } while from != nil && pages < 20
            let refused = await DirectoryScenario.failure { () async throws(NetworkFailure) in
                _ = try await scenario.bobReader.outsiderHistory(closed, from: nil)
            }
            let members = try await scenario.executor.expect(GetMembersByRoom(roomId: open), as: scenario.alice).chunk ?? []

            // Assert
            #expect(listed.contains(open))
            #expect(!listed.contains(closed))
            #expect(events.compactMap(PreviewIntegrationTests.body) == (1...25).reversed().map { "open \($0)" })
            #expect(events.last.map(PreviewIntegrationTests.type) == "m.room.create")
            #expect(pages >= 3 && pages < 20)
            guard case .rejected(let kind, _)? = refused else {
                Issue.record("the members-only room answered \(String(describing: refused))")
                return
            }
            #expect(kind == .forbidden)
            #expect(members.count == 1)
        }
    }
}
