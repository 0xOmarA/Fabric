import FabricCore
import FabricE2EE
import Testing

/// The steps of the key requests' ask-again pace (EI 1.22): 1, 6 and 24 hours after the previous ask, then none.
struct KeyRequestPaceTests {
    /// Each count of asks again names its step; from the third on there is none.
    @Test func eachAskNamesItsStepAndTheThirdIsTheLast() {
        // Arrange
        let start = ServerInstant(milliseconds: 1_000_000)

        // Act
        let due = (0...4).map { KeyRequestPace.due(asks: Int64($0), askedAt: start) }

        // Assert
        #expect(due == [start.advanced(by: .seconds(3_600)), start.advanced(by: .seconds(21_600)), start.advanced(by: .seconds(86_400)), nil, nil])
    }
}
