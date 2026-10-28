import FabricTestScratchTesting
import Foundation
import Testing

/// A scratch checkout for `scripts/lint/parity.sh`: the parity script itself, an old lint script committed at HEAD,
/// a new one in the working tree and the design-token fixtures `L29/bad-colour` and `L29/good`.
///
/// The stand-in scripts know the design-token rule by one id each, as the former script (L17) and the engine (L29)
/// do, and report `Sources/FabricUI/Bad.swift` of a root under that id only; any other id prints clean, as the
/// former script did for an id it did not know.
struct ParityCheckout {
    /// The checkout root.
    let root: LintRoot
    /// The output folder handed to every parity run.
    let output: URL

    /// Makes the checkout with an old script that knows the design-token rule as `oldID` and a new one that knows
    /// it as `newID`.
    static func make(oldID: String, newID: String) throws -> ParityCheckout {
        let root = try LintRoot.make()
        let parity = root.url.appending(path: "scripts/lint/parity.sh")
        try FileManager.default.createDirectory(
            at: parity.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Tooling.script("lint/parity.sh"), to: parity)
        try root.write("Tests/FabricToolingTests/Fixtures/lint/L29/bad-colour/Sources/FabricUI/Bad.swift", "let tint = Color.red\n")
        try root.write("Tests/FabricToolingTests/Fixtures/lint/L29/good/Sources/FabricUI/Good.swift", "let tint = Tint.accent\n")
        try writeLint(at: root, knowing: oldID)
        try root.git(["init", "-q", "-b", "develop"])
        try root.git(["add", "-A"])
        try root.git(["commit", "-q", "-m", "old"])
        try writeLint(at: root, knowing: newID)
        let output = try Tooling.makeScratchDirectory().appending(path: "parity", directoryHint: .isDirectory)
        return ParityCheckout(root: root, output: output)
    }

    /// Writes the stand-in `scripts/lint.sh` that knows the design-token rule as `id`.
    private static func writeLint(at root: LintRoot, knowing id: String) throws {
        let script = #"""
            #!/bin/bash
            root=""
            rules=""
            while [ $# -gt 0 ]; do
                case "$1" in
                    --root) root="$2"; shift 2 ;;
                    --rules) rules="$2"; shift 2 ;;
                    *) shift ;;
                esac
            done
            if [ "$rules" = "DESIGN_ID" ] && [ -f "$root/Sources/FabricUI/Bad.swift" ]; then
                echo "DESIGN_ID Sources/FabricUI/Bad.swift:1: literal colour outside Sources/FabricUI/Design/"
                echo "lint: 1 finding(s)" >&2
                exit 1
            fi
            echo "lint: clean" >&2
            exit 0

            """#.replacingOccurrences(of: "DESIGN_ID", with: id)
        try root.write("scripts/lint.sh", script)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: root.url.appending(path: "scripts/lint.sh").path())
    }

    /// Runs one parity mode on the fixture corpora (`--corpora fx`), with `--ref HEAD` for capture-old.
    func parity(_ mode: String) throws -> ProcessResult {
        let reference = mode == "capture-old" ? ["--ref", "HEAD"] : []
        return try Tooling.run(
            root.url.appending(path: "scripts/lint/parity.sh"),
            arguments: [mode] + reference + ["--out", output.path(percentEncoded: false), "--corpora", "fx"])
    }
}

/// The parity oracle of the lint engine (`scripts/lint/parity.sh`, CR-W13-24): the old script's design-token rule
/// L17 is the engine's L29, and a reference run that compared nothing must not pass for parity.
@Suite(.scratchDirectory)
struct LintParityTests {
    /// The fixtures of the design-token rule live under L29 since the renumbering, so the old script must run them
    /// with its own id L17; run with L29 it printed clean and every bad fixture showed as a difference although
    /// the engine matched it byte for byte.
    @Test func parityRunsTheL29FixturesWithL17OnTheOldScriptAndFindsAMatchingEngineIdentical() throws {
        // Arrange
        let checkout = try ParityCheckout.make(oldID: "L17", newID: "L29")

        // Act
        let capture = try checkout.parity("capture-old")
        let run = try checkout.parity("run-new")
        let compare = try checkout.parity("compare")

        // Assert
        #expect(capture.status == 0)
        #expect(run.status == 0)
        #expect(compare.standardOutput == "parity: 2 runs compared, 0 differ, 1 finding lines in the references\n")
        #expect(compare.status == 0)
    }

    /// An old script that did not run the rule prints clean on a bad fixture; when the new side does the same the
    /// pair is identical, yet it proves nothing, so compare reports the reference as void and fails.
    @Test func parityFailsWhenTheOldScriptFoundNothingInABadFixture() throws {
        // Arrange
        let checkout = try ParityCheckout.make(oldID: "none", newID: "none")

        // Act
        _ = try checkout.parity("capture-old")
        _ = try checkout.parity("run-new")
        let compare = try checkout.parity("compare")

        // Assert
        #expect(
            compare.standardOutput
                == "VOID reference fx-L29-bad-colour/L29: the old script found nothing in a bad fixture, so it did not run the rule\n"
                + "parity: 2 runs compared, 1 differ, 0 finding lines in the references\n")
        #expect(compare.status == 1)
    }
}
