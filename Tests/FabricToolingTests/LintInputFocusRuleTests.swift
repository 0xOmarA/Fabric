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
        let missing = ["L45/bad-focus", "L45/bad-global-input", "L45/bad-xcui", "L45/good", "L45/real-pointer-exception", "L45/real-pointer-unchecked"]
            .filter { !names.contains($0) }

        // Assert
        #expect(missing.isEmpty)
    }

    /// L45's one exception (the lead's decision of 2026-11-24 on the owner's lift of 2026-11-21 while he travels) stays one
    /// place: the rule lists exactly the acceptance driver's `realPointerAct`, and in the driver that function checks the
    /// runner's --may-come-forward, the marker that the owner is away and the copy's window in front under the point before
    /// it warps the pointer or posts to the session, which nothing else in the driver does; the kit passes the first two
    /// only when they hold. A second entry, a lost check or a warp elsewhere fails here. The warp's and the tap's names are
    /// put together from parts, so this test's own text holds neither (L45 reads string contents).
    @Test func theRealPointerExceptionIsOneFunctionThatChecksItsThreeConditions() throws {
        // Arrange
        let root = Tooling.repositoryRoot
        let rule = try String(contentsOf: root.appending(path: "scripts/lint/rules/L45.pm"), encoding: .utf8)
        let driver = try String(contentsOf: root.appending(path: "scripts/acceptance/axdrive.swift"), encoding: .utf8)
        let kit = try String(contentsOf: root.appending(path: "scripts/acceptance/kit.py"), encoding: .utf8)

        // Act
        let listLine = rule.split(separator: "\n").first { $0.hasPrefix("our @EXCEPTIONS = (") }.map(String.init) ?? ""
        let entries = listLine.components(separatedBy: "['").count - 1
        let lines = driver.components(separatedBy: "\n")
        let start = lines.firstIndex { $0.hasPrefix("func realPointerAct(") }
        let end = start.flatMap { first in lines[(first + 1)...].firstIndex { $0.hasPrefix("}") } }
        let warp = "CGWarpMouse" + "CursorPosition("
        let tap = ".post" + "(tap:"
        let moves = lines.indices.filter { lines[$0].contains(warp) || lines[$0].contains(tap) }
        let firstMove = moves.first { index in start.map { index > $0 } ?? false }
        let beforeMove = start.flatMap { first in firstMove.map { lines[first..<$0].joined(separator: "\n") } } ?? ""
        let outside = moves.filter { index in !(start.map { index > $0 } ?? false && end.map { index < $0 } ?? false) }
        let kitOptions = kit.components(separatedBy: "    def real_pointer_options(").dropFirst().first ?? ""

        // Assert
        #expect(entries == 1 && listLine.contains("['scripts/acceptance/axdrive.swift', 'realPointerAct']"), "\(listLine)")
        #expect(start != nil && end != nil && firstMove != nil)
        #expect(beforeMove.contains("guard mayComeForward"))
        #expect(beforeMove.contains("awayMarker.hasSuffix(\"/.build/owner-away\"), FileManager.default.fileExists(atPath: awayMarker)"))
        #expect(beforeMove.contains("kCGWindowOwnerPID"))
        #expect(outside.isEmpty, "warps or session posts outside realPointerAct at lines \(outside.map { $0 + 1 })")
        #expect(kitOptions.contains("if not MAY_COME_FORWARD:") && kitOptions.contains("if not OWNER_AWAY.exists():"))
    }
}
