import AppKit
import FabricAppRole
import FabricCore
import FabricPlatform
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
        let asked = AppLaunchOptionsTests.isolated([WindowScreenRequest.variable: WindowScreenRequest.builtin])
        let options = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: asked, benchmarks: .excluded)
        let unasked = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: AppLaunchOptionsTests.isolated([:]), benchmarks: .excluded)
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

    /// A quit the app asks for itself (the agent passed one on, from a main-actor task) never calls `terminate:` on the
    /// asking stack: it is handed to a run-loop turn of its own, which quits once when it runs. Begun inside a job of the
    /// main queue, the delegate's later reply could never run and the app would stay up (A13, `RunLoopQuitTurn`).
    @Test func aQuitTheAppAsksForBeginsOnARunLoopTurnOfItsOwn() {
        // Arrange
        let application = RecordingApplication()
        let turn = RecordingQuitTurn()
        let activation = SystemActivation(choice: .activates, application: application, quitTurn: turn)

        // Act
        activation.requestQuit()
        let onTheAskingStack = application.terminations
        turn.runAll()

        // Assert
        #expect(onTheAskingStack == 0)
        #expect(turn.started == 1)
        #expect(application.terminations == 1)
    }

    /// The app's parts start their quits on the main run loop's own turn.
    @Test func theAppsActivatorStartsItsQuitsOnTheRunLoop() throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "quit-turn"))
        let options = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: AppLaunchOptionsTests.isolated([:]), benchmarks: .excluded)

        // Act
        let parts = InterfaceParts.production(
            recording: LoggedLaunchRecording(), frames: DisplayLinkFrames(), time: ManualTimeSource().timeSource, devices: options.devices,
            paths: paths, activation: options.activation)
        let turn = (parts.activator as? SystemActivation)?.quitTurn

        // Assert
        #expect(turn is RunLoopQuitTurn)
    }
}

/// A quit turn that keeps the quits it is handed until the test runs them.
@MainActor
private final class RecordingQuitTurn: QuitStarting {
    /// The quits handed over and not run yet.
    private var waiting: [@MainActor () -> Void] = []
    /// How many were handed over.
    private(set) var started = 0

    /// Keeps `quit`.
    nonisolated func start(_ quit: @escaping @MainActor () -> Void) {
        MainActor.assumeIsolated {
            started += 1
            waiting.append(quit)
        }
    }

    /// Runs the quits handed over.
    func runAll() {
        let quits = waiting
        waiting = []
        quits.forEach { $0() }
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

    /// The quits asked for.
    private(set) var terminations = 0

    /// Records a quit.
    func terminate(_ sender: Any?) {
        terminations += 1
    }
}
