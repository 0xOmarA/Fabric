import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Quit always does something the person can see (PN 1.10.4, DESIGN.md 3.30.4; the owner's work Mac, 2026-11-13: fourteen
/// "App termination blocked by modal sheet" lines while ⌘Q did nothing). Each case runs in a process of its own
/// (`QuitChildProcess`), since the path under test is AppKit's real `terminate:` on the shared application object: the
/// child names `FabricApplication` first, installs the app's main menu (`MainMenuBuilder`), attaches a real sheet of a
/// kind the app shows to an off-screen window, and quits by the menu's ⌘Q key equivalent or by a log-out quit Apple
/// event sent to itself. Its delegate records each request AppKit asks it about and cancels it, so nothing ends; the
/// child never activates. Where AppKit refuses because a sheet is attached, the delegate is never asked and AppKit beeps:
/// the test bundles' beep guard (FabricTestBeeps) silences that beep and counts it, so the refusal is heard without a
/// sound on the Mac.
///
/// AppKit attaches a sheet only through the window server, so the suite is part of the opt-in `gui` suite (its name holds
/// "Gui"; `scripts/test.sh gui --opt-in`, or `FABRIC_OPT_IN_SUITE=gui`), never of the gating ones: its windows lie off
/// every display and its children never activate, so it takes neither the screen nor the focus.
@Suite(.scratchDirectory)
struct QuitPathGuiTests {
    /// Whether the run opted into the `gui` suite.
    static var optedIn: Bool {
        ProcessInfo.processInfo.environment["FABRIC_OPT_IN_SUITE"] == "gui"
    }

    /// The quit paths beyond the separately tested reassigned key.
    static var scenarios: [QuitScenario] {
        QuitScenario.allCases.filter { $0 != .assignedKey }
    }

    /// What each case must show.
    @Test(.enabled(if: QuitPathGuiTests.optedIn), arguments: QuitPathGuiTests.scenarios)
    func quitAlwaysAnswers(scenario: QuitScenario) async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "quit-path-\(scenario.rawValue)")

        // Act
        let result = try await QuitChild.run(scenario, folder: folder)

        // Assert
        #expect(result == scenario.expected, "\(scenario): \(result)")
    }
}

/// A child process of this test bundle that runs one `QuitScenario` and writes what happened.
enum QuitChild {
    /// The environment value naming the scenario.
    static let scenarioVariable = "FABRIC_QUIT_CHILD_SCENARIO"
    /// The environment value naming the folder the child writes its result into.
    static let folderVariable = "FABRIC_QUIT_CHILD_FOLDER"
    /// The result file's name.
    static let resultName = "result.json"

    /// Runs `scenario` in a child process and returns its result once it exited.
    static func run(_ scenario: QuitScenario, folder: URL) async throws -> QuitOutcome {
        let arguments = ProcessInfo.processInfo.arguments
        guard let bundleFlag = arguments.firstIndex(of: "--test-bundle-path"), bundleFlag + 1 < arguments.count, let helper = arguments.first else {
            throw QuitChildError.unsupportedRunner
        }
        let bundle = arguments[bundleFlag + 1]
        let process = Process()
        process.executableURL = URL(filePath: helper)
        process.arguments = ["--test-bundle-path", bundle, "--filter", "QuitChildProcess", bundle, "--testing-library", "swift-testing"]
        var environment = ProcessInfo.processInfo.environment
        environment[scenarioVariable] = scenario.rawValue
        environment[folderVariable] = folder.path(percentEncoded: false)
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
            process.terminationHandler = { _ in finished.resume() }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                finished.resume()
            }
        }
        let url = folder.appending(path: resultName)
        guard let data = try? Data(contentsOf: url) else {
            throw QuitChildError.noResult(status: process.terminationStatus)
        }
        return try JSONDecoder().decode(QuitOutcome.self, from: data)
    }
}

/// Why a child gave no result.
enum QuitChildError: Error {
    /// The tests were not started by SwiftPM's testing helper, so the child cannot be started the same way.
    case unsupportedRunner
    /// The child exited with this status without writing its result.
    case noResult(status: Int32)
}

/// What a child saw.
struct QuitOutcome: Codable, Equatable, Sendable, CustomStringConvertible {
    /// The requests AppKit asked the delegate about, in order (`quitFabric`, `sessionEnds`), before any answer.
    var asked: [String]
    /// Whether a question about the open sheet was attached on top of it.
    var askedOverTheSheet: Bool
    /// The requests asked after the person answered Quit to that question (empty when there was none).
    var askedAfterAnswering: [String]
    /// How many sheets were attached when AppKit last asked the delegate, or at the end when it never did (the moment
    /// AppKit decides whether a sheet blocks it).
    var sheetsLeft: Int
    /// How many beeps AppKit made (silenced and counted by the test bundles' guard): a refused quit beeps once.
    var beeps: Int

    var description: String {
        "asked \(asked), question over the sheet \(askedOverTheSheet), asked after answering \(askedAfterAnswering), sheets left \(sheetsLeft), "
            + "beeps \(beeps)"
    }
}

/// The states a quit meets, each with the sheet it has and the route it takes.
enum QuitScenario: String, CaseIterable, Sendable, Codable, CustomTestStringConvertible {
    /// No sheet: ⌘Q reaches the delegate.
    case noSheet
    /// A reassigned Quit key reaches the native termination delegate.
    case assignedKey
    /// A text field being edited, no sheet: ⌘Q, a menu key equivalent, reaches the delegate all the same.
    case textBeingEdited
    /// The first-run pages (a `SheetWindow`), which the interface takes down without loss: ⌘Q reaches the delegate.
    case firstRunPages
    /// A form with work in it (a `SheetWindow` the interface keeps): ⌘Q asks over it; Quit then reaches the delegate.
    case formWithWork
    /// A SwiftUI sheet of the Settings window (as `FormSheet` is shown): ⌘Q asks over it; Quit then reaches the delegate.
    case settingsSheet
    /// An alert sheet the interface keeps (a question with consequences): ⌘Q asks over it; Quit then reaches the delegate.
    case alertSheet
    /// The quit question itself shows: ⌘Q brings it forward and asks nothing more.
    case quitQuestionShows
    /// Log out with a form open: the log-out request reaches the delegate at once, every sheet ended, nothing asked.
    case logOutWithAForm
    /// The Dock's Quit or a script's: a quit Apple event with a form open asks over it; Quit then reaches the delegate.
    case quitEventWithAForm

    var testDescription: String { rawValue }

    /// The outcome the fixed app gives.
    var expected: QuitOutcome {
        switch self {
        case .noSheet, .assignedKey, .textBeingEdited, .firstRunPages:
            QuitOutcome(asked: ["quitFabric"], askedOverTheSheet: false, askedAfterAnswering: [], sheetsLeft: 0, beeps: 0)
        case .formWithWork, .settingsSheet, .alertSheet, .quitEventWithAForm:
            QuitOutcome(asked: [], askedOverTheSheet: true, askedAfterAnswering: ["quitFabric"], sheetsLeft: 0, beeps: 0)
        case .quitQuestionShows:
            QuitOutcome(asked: [], askedOverTheSheet: false, askedAfterAnswering: [], sheetsLeft: 1, beeps: 0)
        case .logOutWithAForm:
            QuitOutcome(asked: ["sessionEnds"], askedOverTheSheet: false, askedAfterAnswering: [], sheetsLeft: 0, beeps: 0)
        }
    }

    /// The scenario this process runs as a child, if it is one.
    static var current: QuitScenario? {
        ProcessInfo.processInfo.environment[QuitChild.scenarioVariable].flatMap(QuitScenario.init(rawValue:))
    }
}
