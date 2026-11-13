import AppKit
import FabricAppRole
import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// A test copy whose run asks for the built-in display (`FABRIC_WINDOW_SCREEN=builtin`, which the acceptance runner and
/// the machine queue set) never activates itself or bounces its Dock tile to show a destination, so it never takes the
/// person's keyboard, menu bar or Dock; the shipping app activates whatever its environment says.
@MainActor
@Suite(.scratchDirectory)
struct SuiteActivationTests {
    /// `environment` with a data root and keychain run of the test's own, without which a suite bundle is refused.
    static func isolated(_ environment: [String: String]) -> [String: String] {
        environment.merging(["FABRIC_DATA_ROOT": "/Volumes/Scratch/suite/root", "FABRIC_KEYCHAIN_RUN": "suite"]) { own, _ in own }
    }

    /// A bundle without the suite mark activates for a destination even when its environment asks for the built-in
    /// display.
    @Test func productionBundleActivatesWhateverTheRunAsks() throws {
        // Arrange
        let environment = [WindowScreenRequest.variable: WindowScreenRequest.builtin]

        // Act
        let options = try AppLaunchOptions.read(bundle: Bundle(for: ActivationBundleMarker.self), arguments: ["Fabric"], environment: environment)

        // Assert
        #expect(options.activation == .activates)
        #expect(AppLaunchOptions.production.activation == .activates)
    }

    /// A test copy that asks for the built-in display is handed a destination and neither activates nor asks for
    /// attention, through the activator the app's parts are built with; without the request it activates as shipped.
    @Test func aCopyThatAsksForTheBuiltInDisplayNeverActivatesForADestination() throws {
        // Arrange
        let options = try AppLaunchOptions.suite(
            arguments: ["Fabric"], environment: Self.isolated([WindowScreenRequest.variable: WindowScreenRequest.builtin]), benchmarks: .excluded)
        let unasked = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: Self.isolated([:]), benchmarks: .excluded)
        let time = ManualTimeSource().timeSource
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "activation"))
        let parts = InterfaceParts.production(
            recording: LoggedLaunchRecording(), frames: DisplayLinkFrames(), time: time, devices: options.devices, paths: paths,
            activation: options.activation)
        let withheld = RecordingApplication()
        let allowed = RecordingApplication()

        // Act
        SystemActivation(choice: options.activation, application: withheld).activateForDestination()
        SystemActivation(choice: unasked.activation, application: allowed).activateForDestination()

        // Assert
        #expect(options.activation == .withinApp)
        #expect((parts.activator as? SystemActivation)?.choice == .withinApp)
        #expect(withheld.activations == 0)
        #expect(withheld.attentionRequests == 0)
        #expect(allowed.activations == 1)
    }
}

/// A class of the test bundle, whose `Info.plist` has no `FabricTestSuite` key.
private final class ActivationBundleMarker {}

/// An application that records what it was asked and never activates.
@MainActor
private final class RecordingApplication: ActivatableApplication {
    /// Active, so no attention request follows an activation.
    let isActive = true
    /// The activations asked for.
    private(set) var activations = 0
    /// The Dock bounces asked for.
    private(set) var attentionRequests = 0

    /// Records an activation.
    func activate() {
        activations += 1
    }

    /// Records a Dock bounce.
    func requestUserAttention(_ requestType: NSApplication.RequestUserAttentionType) -> Int {
        attentionRequests += 1
        return 0
    }
}
