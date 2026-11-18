import FabricAPI
import FabricCore
import FabricPresentation
import FabricWork
import Testing

@testable import FabricUI

/// A server refusing an address (W12.2, R041): `M_BAD_ALIAS` on a publish or a canonical-alias write ends the command
/// as a typed refusal the room settings form explains, not as a general failure.
struct AddressFailureWordingTests {
    /// `M_BAD_ALIAS` reads as the bad-alias refusal with the form's sentence, and `M_ROOM_IN_USE` as a taken address.
    @Test func badAliasEndsAsATypedRefusalTheFormExplains() throws {
        // Arrange
        let bad = TerminalReason.rejected(try ErrorCode("M_BAD_ALIAS"))
        let taken = TerminalReason.rejected(try ErrorCode("M_ROOM_IN_USE"))

        // Act
        let failures = [RoomAdminFailure(bad), RoomAdminFailure(taken)]

        // Assert
        #expect(failures == [.connection(.refused(.badAlias)), .connection(.refused(.roomInUse))])
        #expect(failures.map(RoomAdminCopy.failure) == ["That address is not valid.", "That address is already taken."])
    }
}
