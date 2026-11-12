import FabricAppRole
import FabricCore
import FabricPlatform
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The shipping app's "Export Logs…" (PN 1.14): the parts `AppRole` builds give the Help menu's sheet and Settings →
/// Advanced the exporter that asks the agent for its entries through the data root's exchange folder, so a user who is
/// not an administrator gets the agent's lines too (the exchange itself: `AgentLogExportTests`, `LogExportExchangeTests`).
@MainActor
struct ExportLogsWiringTests {
    /// `InterfaceParts.production` exports through `AppLogExporter` over the exchange folder of the data root it is given.
    @Test func shippingPartsExportThroughTheAgentExchangeOfTheDataRoot() {
        // Arrange
        let time = ManualTimeSource().timeSource
        let paths = FabricPaths(root: FileManager.default.temporaryDirectory.appending(path: "fabric-export-wiring-unused"))

        // Act
        let parts = InterfaceParts.production(recording: LoggedLaunchRecording(), frames: DisplayLinkFrames(), time: time, devices: .silent, paths: paths)

        // Assert
        let exporter = parts.exporter as? AppLogExporter
        #expect(exporter?.exchange.folder == LogExportFolder(paths: paths))
    }
}
