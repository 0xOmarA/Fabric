import FabricAppRole
import FabricCore
import FabricUI
import FabricVoIP
import Testing

/// Call Back in an ended window reads each call start's outcome as the main window's call button does (K9): every
/// refusal has its words, and a placed call, the room's own call brought forward, or an account that left say nothing.
struct CallBackOutcomeMappingTests {
    /// The outcome of each call start, in the ended window's terms.
    @Test func everyRefusalOfACallStartIsSaid() throws {
        // Arrange
        let key = CallKey(room: try RoomId("!back:fabric.test"), call: try CallID("c1"))
        let starts: [CallStartOutcome] = [
            .placed(key), .notOneToOne, .peerUnreadable, .needsFullAccount, .belowInviteLevel, .refused(.anotherCallActive), .refused(.sessionInRoom),
            .refused(.identifierUnavailable), .captureFailed(.noDevice(.microphone)), .accountLeft,
        ]

        // Act
        let read = starts.map { AccountCalls.callBackOutcome(of: $0) }

        // Assert
        #expect(
            read == [
                .placed, .refused(.notOneToOne), .refused(.peerUnreadable), .refused(.needsFullAccount), .refused(.belowInviteLevel),
                .refused(.anotherCall), .placed,
                .refused(.notStarted), .refused(.notStarted), .placed,
            ])
    }
}
