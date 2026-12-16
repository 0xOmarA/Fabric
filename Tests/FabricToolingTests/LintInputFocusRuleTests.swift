import FabricTestScratchTesting
import Foundation
import Testing

@Suite(.scratchDirectory)
struct LintInputFocusRuleTests {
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
