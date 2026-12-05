import Testing

/// ES-B11's switch (`OwnerAtTheMac`): `app.idleCPU` takes the focus, so its report leg runs only when the owner says by
/// hand that they are at the Mac.
struct OwnerAtTheMacTests {
    /// The owner's variable set to 1 says the owner is there; unset or set to anything else it does not.
    @Test func ownerIsAtTheMacOnlyWhenTheyMarkedItByHand() {
        // Arrange
        let marked = ["FABRIC_OWNER_AT_THE_MAC": "1"]

        // Act
        let byHand = OwnerAtTheMac.isPresent(in: marked)
        let unmarked = OwnerAtTheMac.isPresent(in: [:])
        let otherValue = OwnerAtTheMac.isPresent(in: ["FABRIC_OWNER_AT_THE_MAC": "yes"])
        let screenAlone = OwnerAtTheMac.isPresent(in: ["FABRIC_WINDOW_SCREEN": "builtin"])

        // Assert
        #expect(byHand)
        #expect(!unmarked)
        #expect(!otherValue)
        #expect(!screenAlone)
    }
}
