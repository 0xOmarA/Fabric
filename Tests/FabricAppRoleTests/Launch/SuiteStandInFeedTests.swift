import FabricAppRole
import FabricCore
import FabricCallMedia
import FabricUI
import Foundation
import Testing

/// A test copy launched with `FABRIC_SUITE_FEED=stand-in` has the stand-in feed: one stand-in camera, present and
/// allowed, the engine's stand-in policy and its picker, so a look sees a call's video and a shared screen on one Mac
/// without a camera, a microphone, screen recording or a prompt (A13, A52, C-293); without it a copy keeps the silent
/// stand-ins.
@MainActor
struct SuiteStandInFeedTests {
    /// Mistake: the switch ignored; the stand-in copy listing no camera, asking, or keeping the silent engine policy; a
    /// copy without the switch given the stand-in feed.
    @Test func theFeedSwitchGivesACopyTheStandInCameraAndScreen() throws {
        // Arrange
        let environment = ["FABRIC_DATA_ROOT": "/Volumes/Scratch/suite/root", "FABRIC_KEYCHAIN_RUN": "stand-in"]

        // Act
        let standIn = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: environment.merging(["FABRIC_SUITE_FEED": "stand-in"]) { $1 }, benchmarks: .excluded)
        let silent = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: environment, benchmarks: .excluded)
        let capture = standIn.devices.capture()

        // Assert
        #expect(standIn.devices == .standInFeed)
        #expect(silent.devices == .silent)
        #expect(standIn.devices.callMedia == .standInFeed && silent.devices.callMedia == .suiteBundle)
        #expect(capture.cameras.cameras().map(\.uniqueID) == [StandInCameras.uniqueID])
        #expect(capture.access.authorization(for: .camera) == .authorized && capture.access.presence(of: .camera) == .present)
        #expect(standIn.devices.callSurfaces == .amongOwnWindows)
    }
}
