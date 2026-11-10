import FabricTestScratchTesting
import Foundation
import Testing

/// Lint L45 (input and focus; the product owner's rule of 2026-11-09, docs/TESTING.md section 2 "UI"): a global input
/// post in any source of Sources/, Tests/ or scripts/, XCUI input or an XCUI launch outside a class of Tests/XCUI that
/// skips under the window-screen request first, an open without `-g` and an unconditional `activates = true` in test
/// code or the probe are findings, so the merge gate, which lints every change whole, refuses them wherever they land.
/// Each case has its fixture with its exact findings.
@Suite(.scratchDirectory)
struct LintInputFocusRuleTests {
    /// The fixture roots of L45, by name.
    static let fixtures: [BoundaryFixture] = {
        let folder = Tooling.lintFixtures.appending(path: "L45", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().map {
            BoundaryFixture(rule: "L45", name: $0, directory: folder.appending(path: $0, directoryHint: .isDirectory))
        }
    }()

    /// Global posts are found in production Swift, test Swift, Objective-C, a peer's Python and a script's AppleScript,
    /// each named with its line: a tap post (`CGEventTapPostEvent`, `.tapPostEvent(`), a key posted through
    /// Accessibility, AppleScript's `keystroke` with a string, a key constant or an expression, `key down` with a key,
    /// `cliclick`, `pyautogui` and `pynput`, scripts/research/ included; XCUI clicks, keys and launches outside a class
    /// whose `setUp` skips first (a skip after the launch, a skip on another variable, a click outside Tests/XCUI); an
    /// open without `-g` in Swift, in shell (after `&&` or `then` too) and in Python (an argument list, a command
    /// string), production code included; `activates = true` in a test and in the probe, and a test's
    /// `OpenConfiguration` whose function never sets `activates`. Not found: the same in comments, a post to one
    /// process, a variable named `keystroke` and prose naming a key, a skipping class and its extension, an open with
    /// `-g`, an activation the run allows, production's own `activates = true` and default configuration, and a
    /// fixture folder.
    @Test(arguments: Self.fixtures)
    func inputAndFocusAreRefusedWhereverTheyLie(fixture: BoundaryFixture) async throws {
        // Arrange
        let root = try Tooling.copyToScratch(fixture.directory)
        let expected = try fixture.expectedFindings()

        // Act
        let result = try await Tooling.run(Tooling.script("lint.sh"), arguments: ["--root", root.path(percentEncoded: false), "--rules", "L45"])

        // Assert
        #expect(result.standardOutput == expected)
        #expect(result.status == (expected.isEmpty ? 0 : 1))
    }

    /// The fixture set covers every kind of finding and the conforming forms; a folder that went missing would silently
    /// drop a case.
    @Test func everyInputAndFocusCaseHasItsFixture() {
        // Arrange
        let names = Set(Self.fixtures.map(\.testDescription))

        // Act
        let missing = ["L45/bad-focus", "L45/bad-global-input", "L45/bad-xcui", "L45/good"].filter { !names.contains($0) }

        // Assert
        #expect(missing.isEmpty)
    }
}
