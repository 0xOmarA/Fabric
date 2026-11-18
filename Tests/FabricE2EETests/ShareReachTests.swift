import FabricCore
@testable import FabricE2EE
import Testing

/// How far back a refused device that qualifies later reads (EI 1.18): from the first message it was refused while the
/// session is at most seven days old on the homeserver's clock, else from the next message only, so a widened choice never
/// opens messages older than the week its words name.
struct ShareReachTests {
    /// A session created exactly seven days ago reaches back; one a millisecond older, or any session while the server's
    /// time is unknown, does not.
    @Test func aSessionReachesBackForSevenDaysOfServerTime() {
        // Arrange
        let now = ServerInstant(milliseconds: 1_800_000_000_000)
        let week: Int64 = 7 * 24 * 3_600_000

        // Act
        let atTheWeek = ShareContext.reaches(createdAt: ServerInstant(milliseconds: now.milliseconds - week), now: .known(now))
        let pastTheWeek = ShareContext.reaches(createdAt: ServerInstant(milliseconds: now.milliseconds - week - 1), now: .known(now))
        let unknown = ShareContext.reaches(createdAt: now, now: .unknown(.notYetLoaded))

        // Assert
        #expect(atTheWeek)
        #expect(!pastTheWeek)
        #expect(!unknown)
    }

    /// A device refused from message 2 of a session now at message 9 is shared from 2 while the session reaches back, and
    /// from 9, the next message, once it does not.
    @Test func aLateShareStartsAtTheRefusedMessageOnlyWithinTheReach() throws {
        // Arrange
        let room = try RoomId("!reach:fabric.test")
        let session = try MegolmSessionId("c2Vzc2lvbiByZWFjaA")
        let within = ShareContext(room: room, session: session, nextIndex: 9, reachesBack: true)
        let beyond = ShareContext(room: room, session: session, nextIndex: 9, reachesBack: false)

        // Act
        let fromWithin = within.lateShareStart(refusedAt: 2)
        let fromBeyond = beyond.lateShareStart(refusedAt: 2)

        // Assert
        #expect(fromWithin == 2)
        #expect(fromBeyond == 9)
    }
}
