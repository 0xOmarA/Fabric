import FabricTestScratchTesting
import Foundation
import Testing

/// The two sides of a parity comparison, each with its own output folder under `--out`.
enum ParitySide: String {
    /// The former lint script, captured by `capture-old`.
    case old
    /// The engine, captured by `run-new`.
    case new
}

/// How a `capture-old` run names the source of the old script, among them the two invalid ways.
enum OldScriptSource: CaseIterable, CustomTestStringConvertible {
    /// Neither `--ref` nor `--old-script`.
    case neither
    /// Both `--ref` and `--old-script`, which would leave it open which script is the reference.
    case both

    /// The case's name in the test report.
    var testDescription: String {
        switch self {
        case .neither: "neither --ref nor --old-script"
        case .both: "both --ref and --old-script"
        }
    }

    /// The capture-old arguments that name the source this way, with `oldScript` as the file.
    func arguments(oldScript: URL) -> [String] {
        switch self {
        case .neither: []
        case .both: ["--ref", "HEAD", "--old-script", oldScript.path(percentEncoded: false)]
        }
    }
}

/// What one lint run on one corpus wrote: the triplet `<rule>.{out,err,status}` that `compare` reads.
struct LintRunRecord {
    /// The run's standard output.
    let standardOutput: String
    /// The run's standard error.
    let standardError: String
    /// The run's exit status.
    let status: Int32
}

/// A scratch checkout for `scripts/lint/parity.sh` that holds the parity script and one fixture root,
/// `Fixtures/lint/L29/bad-colour`, with an output folder for its runs.
///
/// The checkout has no git repository: `capture-old` takes the old script from a file (`--old-script`), and the
/// tests write the engine's side of a comparison themselves, so each test starts the parity script once or twice
/// and never the engine. The parity script is started through `/bin/bash` rather than by its path, because macOS
/// assesses a newly written executable on its first exec, which costs up to seconds per copy.
struct ParityCheckout {
    /// The checkout root.
    let root: LintRoot
    /// The output folder handed to every parity run.
    let output: URL

    /// The corpus and rule of the one fixture run, as `compare` names it.
    static let badColourRun = "fx-L29-bad-colour/L29"

    /// The finding the design-token rule reports on the bad fixture, without its leading rule id.
    static let badColourFinding = "Sources/FabricUI/Bad.swift:1: literal colour outside Sources/FabricUI/Design/"

    /// Makes the checkout and an empty output folder.
    static func make() throws -> ParityCheckout {
        let root = try LintRoot.make()
        let parity = root.url.appending(path: "scripts/lint/parity.sh")
        try FileManager.default.createDirectory(
            at: parity.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Tooling.script("lint/parity.sh"), to: parity)
        try root.write("Tests/FabricToolingTests/Fixtures/lint/L29/bad-colour/Sources/FabricUI/Bad.swift", "let tint = Color.red\n")
        let output = try Tooling.makeScratchDirectory().appending(path: "parity", directoryHint: .isDirectory)
        return ParityCheckout(root: root, output: output)
    }

    /// Writes a stand-in for the former `scripts/lint.sh` outside the checkout and returns its location.
    ///
    /// Like the former script, it knows the design-token rule as L17 only and reports `Sources/FabricUI/Bad.swift`
    /// of a root under that id; any other id prints clean, as the former script did for an id it did not know.
    func writeOldScriptStandIn() throws -> URL {
        let script = try Tooling.makeScratchDirectory().appending(path: "old-lint.sh")
        let text = #"""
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
            if [ "$rules" = "L17" ] && [ -f "$root/Sources/FabricUI/Bad.swift" ]; then
                echo "L17 FINDING"
                echo "lint: 1 finding(s)" >&2
                exit 1
            fi
            echo "lint: clean" >&2
            exit 0

            """#.replacingOccurrences(of: "FINDING", with: Self.badColourFinding)
        try text.write(to: script, atomically: true, encoding: .utf8)
        return script
    }

    /// Writes `record` as `side`'s run of the bad fixture, as `capture-old` or `run-new` would have.
    func write(_ record: LintRunRecord, as side: ParitySide) throws {
        let stem = output.appending(path: "\(side.rawValue)/\(Self.badColourRun)")
        try FileManager.default.createDirectory(at: stem.deletingLastPathComponent(), withIntermediateDirectories: true)
        try record.standardOutput.write(to: stem.appendingPathExtension("out"), atomically: true, encoding: .utf8)
        try record.standardError.write(to: stem.appendingPathExtension("err"), atomically: true, encoding: .utf8)
        try "\(record.status)\n".write(to: stem.appendingPathExtension("status"), atomically: true, encoding: .utf8)
    }

    /// Runs `capture-old` on the fixture corpora with the old script taken from `oldScript`.
    func captureOld(oldScript: URL) async throws -> ProcessResult {
        try await parity(["capture-old", "--old-script", oldScript.path(percentEncoded: false)])
    }

    /// Runs `capture-old` on the fixture corpora naming the old script's source as `source` does.
    func captureOld(naming source: OldScriptSource, oldScript: URL) async throws -> ProcessResult {
        try await parity(["capture-old"] + source.arguments(oldScript: oldScript))
    }

    /// Runs `compare` on the fixture corpora.
    func compare() async throws -> ProcessResult {
        try await parity(["compare"])
    }

    /// Runs the checkout's parity script with `arguments`, the output folder and `--corpora fx`.
    private func parity(_ arguments: [String]) async throws -> ProcessResult {
        try await Tooling.run(
            URL(filePath: "/bin/bash"),
            arguments: [root.url.appending(path: "scripts/lint/parity.sh").path(percentEncoded: false)] + arguments
                + ["--out", output.path(percentEncoded: false), "--corpora", "fx"])
    }
}

/// The parity oracle of the lint engine (`scripts/lint/parity.sh`, CR-W13-24): the old script's design-token rule
/// L17 is the engine's L29, and a reference run that compared nothing must not pass for parity.
@Suite(.scratchDirectory)
struct LintParityTests {
    /// The fixtures of the design-token rule live under L29 since the renumbering, so the old script must run them
    /// with its own id L17 and its finding must be compared under L29; run with L29 it printed clean, and compared
    /// as printed its L17 finding differed, so the bad fixture showed as a difference although the engine matched
    /// it byte for byte. The engine's `lint: read N files once, started K tools` line is no difference either.
    @Test func parityRunsTheL29FixturesWithL17OnTheOldScriptAndFindsAMatchingEngineIdentical() async throws {
        // Arrange
        let checkout = try ParityCheckout.make()
        let oldScript = try checkout.writeOldScriptStandIn()
        try checkout.write(
            LintRunRecord(
                standardOutput: "L29 \(ParityCheckout.badColourFinding)\n",
                standardError: "lint: read 1 files once, started 0 tools\nlint: 1 finding(s)\n",
                status: 1),
            as: .new)

        // Act
        let capture = try await checkout.captureOld(oldScript: oldScript)
        let compare = try await checkout.compare()

        // Assert
        #expect(capture.status == 0)
        #expect(compare.standardOutput == "parity: 1 runs compared, 0 differ, 1 finding lines in the references\n")
        #expect(compare.status == 0)
    }

    /// An old script that did not run the rule prints clean on a bad fixture; when the new side does the same the
    /// pair is identical, yet it proves nothing, so compare reports the reference as void and fails.
    @Test func parityFailsWhenTheOldScriptFoundNothingInABadFixture() async throws {
        // Arrange
        let checkout = try ParityCheckout.make()
        let clean = LintRunRecord(standardOutput: "", standardError: "lint: clean\n", status: 0)
        try checkout.write(clean, as: .old)
        try checkout.write(clean, as: .new)

        // Act
        let compare = try await checkout.compare()

        // Assert
        #expect(
            compare.standardOutput
                == "VOID reference fx-L29-bad-colour/L29: the old script found nothing in a bad fixture, so it did not run the rule\n"
                + "parity: 1 runs compared, 1 differ, 0 finding lines in the references\n")
        #expect(compare.status == 1)
    }

    /// The old script comes from a git revision or from a file, never both and never neither: a run with both
    /// would leave it open which one the references hold, so capture-old refuses it as a usage error before it
    /// makes a corpus or runs a script.
    @Test(arguments: OldScriptSource.allCases)
    func captureOldRefusesARunThatDoesNotNameExactlyOneOldScript(_ source: OldScriptSource) async throws {
        // Arrange
        let checkout = try ParityCheckout.make()
        let oldScript = try checkout.writeOldScriptStandIn()

        // Act
        let capture = try await checkout.captureOld(naming: source, oldScript: oldScript)

        // Assert
        #expect(capture.standardError == "parity: capture-old needs exactly one of --ref and --old-script\n")
        #expect(capture.status == 64)
        #expect(!FileManager.default.fileExists(atPath: checkout.output.appending(path: "old").path(percentEncoded: false)))
    }
}
