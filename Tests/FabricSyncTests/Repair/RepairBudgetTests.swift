import FabricCore
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The wall-clock budget of R1-P6 (DC 6.9, 17): a repair of a 20,000-member room is many transactions of under
/// 50 ms, never one. Measured, not counted, so it runs in the bench suite (`scripts/test.sh bench`), alone; the
/// store has DC's projections registered, so every chunk pays for the member index, summaries, counts and the
/// room list as in the app. The scripted `/state` is a weaker oracle for the server; the bound is Fabric's.
@Suite(.serialized, .scratchDirectory)
struct RepairBudgetTests {
    /// Every transaction of the repair stays under 50 ms; the snapshot of 20,002 keys is applied in at least ten
    /// chunks, and the room's state holds every key afterwards.
    @Test func repairOfTwentyThousandMemberRoomStaysUnder50msPerTransaction() async throws {
        // Arrange
        let room = try ServerRoom(tag: "big", head: 11)
        let me = PaginationFixture.me
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        let fixture = try await PaginationFixture.make(
            room,
            projections: [
                RelationsIndex(ownUser: me, plaintext: NoDecryptedPayloads()),
                RoomSummary(ownUser: me, plaintext: NoDecryptedPayloads(), previewWords: words),
                UnreadCounts(account: me, plaintext: NoDecryptedPayloads()), RoomListOrder(), SpaceGraph(),
            ])
        try await fixture.createRoom()
        try await fixture.applySync(try room.sync(since: nil, limit: 20, epoch: 1))
        await fixture.server.setState(ScriptedState.room(room, members: 20_000, name: "Large"))
        var driver = RepairDriver(fixture)

        // Act
        try await driver.finish()
        let keys = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(StateKeyCount.of, NoBindings()).first ?? 0 }

        // Assert
        let slowest = driver.transactions.max { $0.duration < $1.duration }
        #expect(driver.state == .succeeded)
        #expect(driver.transactions.filter { $0.step == .applyState }.count >= 10)
        #expect(slowest.map { $0.duration < .milliseconds(50) } == true, "transactions \(driver.transactions.map { "\($0.step):\($0.duration)" })")
        #expect(keys == 20_002)
    }
}
