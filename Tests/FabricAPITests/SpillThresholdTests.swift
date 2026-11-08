import FabricAPI
import Testing

/// The spill threshold of `/sync` bodies (backbone 2.1, CR-W13-111): production's 4 MiB, a positive lowered size a test
/// may choose, and nothing else.
struct SpillThresholdTests {
    /// The standard threshold is 4 MiB, and a body spills only when it is larger than the threshold.
    @Test func standardThresholdSpillsOnlyBodiesLargerThanFourMebibytes() {
        // Arrange
        let threshold = SpillThreshold.standard

        // Act
        let spills = [4 * 1_024 * 1_024, 4 * 1_024 * 1_024 + 1].map(threshold.exceeded(by:))

        // Assert
        #expect(threshold.bytes == 4 * 1_024 * 1_024)
        #expect(spills == [false, true])
    }

    /// A lowered threshold keeps its size, and a size of zero or below is refused, so no threshold spills an empty body.
    @Test func loweredThresholdKeepsItsSizeAndNoSizeBelowOneByteExists() throws {
        // Arrange
        let sizes = [0, -1]

        // Act
        let lowered = try SpillThreshold(bytes: 1)
        let refused = sizes.map { size in Result { () throws(SpillThresholdError) in try SpillThreshold(bytes: size) } }

        // Assert
        #expect(lowered.bytes == 1)
        #expect([lowered.exceeded(by: 1), lowered.exceeded(by: 2)] == [false, true])
        #expect(refused.map { $0.error } == [.notPositive, .notPositive])
    }
}

/// The failure of a result, as a value.
extension Result where Failure == SpillThresholdError {
    /// The failure, `nil` for a success.
    fileprivate var error: SpillThresholdError? {
        switch self {
        case .success: nil
        case .failure(let failure): failure
        }
    }
}
