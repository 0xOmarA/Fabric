import Testing

/// ES-B11's switch (`OwnerAtTheMac`): `app.idleCPU` takes the focus, so its report leg runs only when the owner says by
/// hand that they are at the Mac, and never in a job of the machine queue, which sets `TESTQ_JOB` and could otherwise
/// pass the owner's variable on from whoever submitted it.
struct OwnerAtTheMacTests {
    /// The owner's variable set to 1 outside the queue says the owner is there; unset, set to anything else, or inside a
    /// queue job it does not.
    @Test func ownerIsAtTheMacOnlyWhenTheyMarkedItByHandOutsideTheQueue() {
        // Arrange
        let marked = ["FABRIC_OWNER_AT_THE_MAC": "1"]

        // Act
        let byHand = OwnerAtTheMac.isPresent(in: marked)
        let inAQueueJob = OwnerAtTheMac.isPresent(in: marked.merging(["TESTQ_JOB": "1110-000000-abcd"]) { first, _ in first })
        let unmarked = OwnerAtTheMac.isPresent(in: [:])
        let otherValue = OwnerAtTheMac.isPresent(in: ["FABRIC_OWNER_AT_THE_MAC": "yes"])
        let queueAlone = OwnerAtTheMac.isPresent(in: ["TESTQ_JOB": "1110-000000-abcd", "FABRIC_WINDOW_SCREEN": "builtin"])

        // Assert
        #expect(byHand)
        #expect(!inAQueueJob)
        #expect(!unmarked)
        #expect(!otherValue)
        #expect(!queueAlone)
    }
}
