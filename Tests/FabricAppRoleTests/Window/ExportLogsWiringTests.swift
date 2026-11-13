import FabricAppRole
import FabricCore
import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The shipping app's "Export Logs…" (PN 1.14): the parts `AppRole` builds give the Help menu's sheet and Settings →
/// Advanced the exporter that asks the agent for its entries through the data root's exchange files, so a user who is
/// not an administrator gets the agent's lines too (the exchange itself: `AgentLogExportTests`, `LogExportExchangeTests`).
@MainActor
@Suite(.scratchDirectory)
struct ExportLogsWiringTests {
    /// The production parts of a suite bundle (`AppDevices.silent`) put the call window and the ring mirror on screen
    /// among the app's own windows, never in front of another application's.
    @Test func suitePartsKeepCallSurfacesAmongTheAppsWindows() throws {
        // Arrange
        let time = ManualTimeSource().timeSource
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "call-surfaces"))

        // Act
        let parts = InterfaceParts.production(recording: LoggedLaunchRecording(), frames: DisplayLinkFrames(), time: time, devices: .silent, paths: paths)

        // Assert
        #expect(parts.callDisplay == .amongOwnWindows)
    }

    /// `InterfaceParts.production` exports through `AppLogExporter` over the exchange of the data root it is given.
    @Test func shippingPartsExportThroughTheAgentExchangeOfTheDataRoot() throws {
        // Arrange
        let time = ManualTimeSource().timeSource
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "export-wiring"))

        // Act
        let parts = InterfaceParts.production(recording: LoggedLaunchRecording(), frames: DisplayLinkFrames(), time: time, devices: .silent, paths: paths)

        // Assert
        let exporter = parts.exporter as? AppLogExporter
        #expect(exporter?.exchange.folder == LogExportFolder(paths: paths))
    }
}
