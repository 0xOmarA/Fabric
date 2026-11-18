import Foundation
import Testing

/// The system suite's launches of a test copy leave AppKit nothing to open as a file (`scripts/suite-launch-arguments`'
/// order rule, row A9 on 2026-11-17): AppKit reads an argument that starts with "-" as a key and the next one as its
/// value, and opens anything left over, and a launch that opens a file is not a plain launch. The rig's list is the
/// shared settings, the quit sheet's silenced reasons, then the flag that takes no value.
@Suite
struct AppBundleRigArgumentsTests {
    /// The rig's list leaves nothing over, carries the shared settings first and ends with the flag.
    @Test func theRigsLaunchArgumentsLeaveNothingToOpen() throws {
        // Arrange
        let suite = try AppBundleRig.suiteLaunchArguments()

        // Act
        let launch = try AppBundleRig.launchArguments([])

        // Assert
        #expect(AppBundleRig.appKitStrays(launch) == [])
        #expect(Array(launch.prefix(suite.count)) == suite)
        #expect(launch.last == "--no-agent-registration")
        #expect(suite.contains("-NSAutoFillHeuristicsEnabled"))
    }

    /// The order the rig had before (the flag first) leaves the quit sheet's silenced reasons over as a file, and the
    /// order the runner had on 2026-11-17 18:41 leaves "NO": the check names each stray.
    @Test func theOldOrdersLeaveTheirStraysNamed() throws {
        // Arrange
        let suite = try AppBundleRig.suiteLaunchArguments()

        // Act
        let rigBefore = AppBundleRig.appKitStrays(["--no-agent-registration"] + AppBundleRig.quitSheetSilenced + suite)
        let runnerAt1841 = AppBundleRig.appKitStrays(["--no-agent-registration"] + suite)

        // Assert
        #expect(rigBefore == [AppBundleRig.quitSheetSilenced[1]])
        #expect(runnerAt1841 == ["NO"])
    }
}
