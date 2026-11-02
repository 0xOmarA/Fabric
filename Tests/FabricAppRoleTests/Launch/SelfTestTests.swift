@testable import FabricAppRole
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The suite self-tests of the app role (backbone 1.4.1, ES-S2, CR-W12-88): which one `--self-test` names, and how the
/// media self-test reports a bundle without a playable ring sound. The passing runs need the bundle itself and run in
/// AA-P5's main-executable leg and in `bundledAppIsHardenedAndCallsStillWork`.
@Suite(.scratchDirectory)
struct SelfTestTests {
    /// No self-test is chosen by `.none`; `.webrtc` and `.media` choose their own.
    @Test func eachChoiceSelectsItsOwnSelfTest() {
        // Arrange
        let choices: [SelfTestChoice] = [.none, .webrtc, .media]

        // Act
        let selected = choices.map(SelfTest.init)

        // Assert
        #expect(selected == [nil, .webrtc, .media])
    }

    /// A bundle without the ring sound, and a "ring sound" that is no media at all, each fail the media self-test
    /// with `EXIT_FAILURE` and one `selfTest` failure naming why.
    @Test func mediaSelfTestFailsWithoutAPlayableSound() async throws {
        // Arrange
        let text = try TestScratch.newFolder(named: "not-media").appending(path: "fabric-ring.caf")
        try Data("not a sound".utf8).write(to: text)
        let missing = RecordedMilestones()
        let unplayable = RecordedMilestones()

        // Act
        let missingStatus = await SelfTest.media(recording: missing, sound: nil)
        let unplayableStatus = await SelfTest.media(recording: unplayable, sound: text)

        // Assert
        #expect(missingStatus == EXIT_FAILURE)
        #expect(missing.milestones == [.selfTest(.failed("the bundle has no Sounds/fabric-ring.caf"))])
        #expect(unplayableStatus == EXIT_FAILURE)
        #expect(unplayable.milestones.count == 1)
        #expect(unplayable.milestones.first != .selfTest(.passed))
        #expect(unplayable.milestones.first?.kind == "selfTest")
    }
}
