import CryptoKit
import Foundation
import Testing

@testable import FabricRichText

/// Fabric's HTML tokenizer and tree builder against the conformance corpora of the HTML standard: html5lib-tests'
/// tokenizer tests and web-platform-tests' tree construction tests (ES 1.7.3).
///
/// Fabric parses message HTML as a fragment and keeps less than a browser's DOM, so both sides are reduced the same
/// way before they are compared (`ConformanceNode`), and a case Fabric's parser cannot take is not applicable: a
/// tokenizer case that starts in a state other than data, or whose tokens a tree builder would switch to raw text; a
/// tree case for a fragment context other than `body` or `div`, only for scripting disabled, that runs scripts while
/// parsing (`scripted_*.dat`), or a frameset document, which has no body for a fragment to stand for. A document case
/// is compared by its body, after the reduction drops what a document puts in its head. Every other case is
/// exact or recorded in `Fixtures/parser-conformance-expectations.txt` with how far it is from the standard
/// (`ConformanceOutcome`). A case that gets worse fails, and so does one that gets better until the file says so.
///
/// Standard oracle: the corpora are the ones browsers and parsers are checked against, not written for Fabric.
struct ParserConformanceTests {
    /// Every corpus file is the one its `SOURCE.md` pins, so the corpus cannot change unnoticed.
    @Test(arguments: [ConformanceCorpus.tokenizerFolder, ConformanceCorpus.treeFolder])
    func corpusFilesAreThePinnedOnes(folder: URL) throws {
        // Arrange
        let pinned = try ConformanceCorpus.pinnedDigests(in: folder)
        let files = try ConformanceCorpus.files(in: folder, suffix: folder == ConformanceCorpus.treeFolder ? ".dat" : ".test")

        // Act
        let digests = try Dictionary(
            uniqueKeysWithValues: files.map { file in
                (file.lastPathComponent, SHA256.hash(data: try Data(contentsOf: file)).map { byte in String(byte >> 4, radix: 16) + String(byte & 0x0F, radix: 16) }.joined())
            })

        // Assert
        #expect(!digests.isEmpty)
        #expect(digests == pinned)
    }

    /// The tokenizer corpus: every applicable case is exact or has its recorded outcome.
    @Test func tokenizerCasesMatchTheirRecordedOutcome() throws {
        // Arrange
        let recorded = try ConformanceRun.recorded()

        // Act
        let run = try ConformanceRun.tokenizer()

        // Assert
        ConformanceRun.writeReport(run, named: "tokenizer")
        let changed = ConformanceRun.changes(in: run, against: recorded, prefix: ".test#")
        #expect(run.results.count > 6_000)
        #expect(changed == [], "update the expectations file: \(changed.joined(separator: "\n"))")
    }

    /// The tree construction corpus: every applicable case is exact or has its recorded outcome.
    @Test func treeConstructionCasesMatchTheirRecordedOutcome() throws {
        // Arrange
        let recorded = try ConformanceRun.recorded()

        // Act
        let run = try ConformanceRun.tree()

        // Assert
        ConformanceRun.writeReport(run, named: "tree")
        let changed = ConformanceRun.changes(in: run, against: recorded, prefix: ".dat#")
        #expect(run.results.count > 1_000)
        #expect(changed == [], "update the expectations file: \(changed.joined(separator: "\n"))")
    }
}

/// One run of a corpus against Fabric's parser.
struct ConformanceRun {
    /// The outcome of one applicable case.
    struct Result {
        /// The case.
        let id: String
        /// How close Fabric came.
        let outcome: ConformanceOutcome
        /// The input and both sides, for the report; made only for a case that is not exact.
        let detail: () -> String
    }

    /// The applicable cases' outcomes.
    var results: [Result] = []
    /// How many cases were not applicable, by reason.
    var notApplicable: [String: Int] = [:]

    /// Start tags after which Fabric's tokenizer reads raw text itself, as a tree builder would make a tokenizer do.
    private static let switchingTags: Set<String> = [
        "script", "style", "xmp", "iframe", "noembed", "noframes", "noscript", "title", "textarea", "plaintext",
    ]

    /// Runs the tokenizer corpus.
    static func tokenizer() throws -> ConformanceRun {
        var run = ConformanceRun()
        for file in try ConformanceCorpus.files(in: ConformanceCorpus.tokenizerFolder, suffix: ".test") {
            for test in try TokenizerCase.cases(in: file) {
                guard let input = test.input, let expected = test.expected else {
                    run.notApplicable["a lone surrogate, which a Swift string cannot hold", default: 0] += 1
                    continue
                }
                guard test.initialStates.isEmpty || test.initialStates.contains("Data state") else {
                    run.notApplicable["starts in a state other than data", default: 0] += 1
                    continue
                }
                let switches = expected.contains { token in
                    guard case .startTag(let name, _) = token else { return false }
                    return switchingTags.contains(name)
                }
                guard !switches else {
                    run.notApplicable["a tag after which a tree builder switches the tokenizer to raw text", default: 0] += 1
                    continue
                }
                let actual = ConformanceToken.merged(
                    HTMLTokenizer(input).map { token -> ConformanceToken in
                        switch token {
                        case .startTag(let tag):
                            .startTag(tag.name, Dictionary(tag.attributes.map { ($0.name, $0.value) }) { first, _ in first })
                        case .endTag(let name): .endTag(name)
                        case .text(let text): .text(text)
                        }
                    })
                let outcome: ConformanceOutcome = actual == expected ? .exact : .tokens
                run.results.append(
                    Result(
                        id: test.id, outcome: outcome,
                        detail: { "\(test.description)\ninput:    \(escaped(input))\nfabric:   \(actual)\nstandard: \(expected)" }))
            }
        }
        return run
    }

    /// Runs the tree construction corpus.
    static func tree() throws -> ConformanceRun {
        var run = ConformanceRun()
        for file in try ConformanceCorpus.files(in: ConformanceCorpus.treeFolder, suffix: ".dat") {
            for test in try TreeCase.cases(in: file) {
                guard !test.scriptingOffOnly else {
                    run.notApplicable["only for scripting disabled", default: 0] += 1
                    continue
                }
                if let context = test.fragmentContext, context != "body", context != "div" {
                    run.notApplicable["a fragment context other than body or div", default: 0] += 1
                    continue
                }
                guard !file.lastPathComponent.hasPrefix("scripted_") else {
                    run.notApplicable["runs scripts while parsing", default: 0] += 1
                    continue
                }
                guard !test.isFramesetDocument else {
                    run.notApplicable["a frameset document, which has no body", default: 0] += 1
                    continue
                }
                let standard = ConformanceNode.reduced(test.document)
                let fabric = ConformanceNode.reduced(TreeBuilder.build(test.data))
                let outcome = ConformanceOutcome.comparing(fabric: fabric, standard: standard)
                run.results.append(
                    Result(
                        id: test.id, outcome: outcome,
                        detail: {
                            """
                            \(test.fragmentContext.map { "fragment in \($0)" } ?? "document")
                            input:    \(escaped(test.data))
                            fabric:   \(fabric.map(\.description).joined())
                            standard: \(standard.map(\.description).joined())
                            fabric seen:   \(VisibleProjection(fabric))
                            standard seen: \(VisibleProjection(standard))
                            """
                        }))
            }
        }
        return run
    }

    /// The recorded outcomes of the cases that are not exact, by case.
    static func recorded() throws -> [String: ConformanceOutcome] {
        let text = try String(contentsOf: ConformanceCorpus.expectations, encoding: .utf8)
        var recorded: [String: ConformanceOutcome] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let parts = line.split(separator: " ")
            guard parts.count >= 2, let outcome = ConformanceOutcome(rawValue: String(parts[1])) else { continue }
            recorded[String(parts[0])] = outcome
        }
        return recorded
    }

    /// The lines of the expectations file that differ from `run` for the cases whose id contains `prefix`: a case
    /// whose outcome changed, and a recorded case that is now exact or no longer exists.
    static func changes(in run: ConformanceRun, against recorded: [String: ConformanceOutcome], prefix: String) -> [String] {
        let actual = Dictionary(uniqueKeysWithValues: run.results.map { ($0.id, $0.outcome) })
        let changed = run.results.compactMap { result -> String? in
            let expected = recorded[result.id] ?? .exact
            return expected == result.outcome ? nil : "\(result.id) \(result.outcome.rawValue) (recorded \(expected.rawValue))"
        }
        let stale = recorded.keys.filter { $0.contains(prefix) && actual[$0] == nil }.map { "\($0) is recorded but not run" }
        return (changed + stale).sorted()
    }

    /// Writes the run's report to the folder `FABRIC_CONFORMANCE_REPORT` names, when it names one.
    static func writeReport(_ run: ConformanceRun, named name: String) {
        guard let folder = ProcessInfo.processInfo.environment["FABRIC_CONFORMANCE_REPORT"] else { return }
        let counts = ConformanceOutcome.allCases.map { outcome in
            "\(outcome.rawValue): \(run.results.count { $0.outcome == outcome })"
        }
        let notApplicable = run.notApplicable.sorted { $0.key < $1.key }.map { "not applicable, \($0.key): \($0.value)" }
        let cases = run.results.filter { $0.outcome != .exact }.map { "## \($0.id) \($0.outcome.rawValue)\n\($0.detail())\n" }
        let lines = run.results.filter { $0.outcome != .exact }.map { "\($0.id) \($0.outcome.rawValue)" }
        let report = (counts + notApplicable + [""] + cases).joined(separator: "\n")
        let directory = URL(filePath: folder, directoryHint: .isDirectory)
        try? report.write(to: directory.appending(path: "\(name).md"), atomically: true, encoding: .utf8)
        try? lines.joined(separator: "\n").write(to: directory.appending(path: "\(name).expectations"), atomically: true, encoding: .utf8)
    }

    /// `text` with control characters and line breaks spelled out, for one-line reports.
    private static func escaped(_ text: String) -> String {
        text.unicodeScalars.map { scalar in
            switch scalar.value {
            case 0x0A: "\\n"
            case 0x0D: "\\r"
            case 0x09: "\\t"
            case 0..<0x20, 0x7F: "\\u{\(String(scalar.value, radix: 16))}"
            default: String(scalar)
            }
        }.joined()
    }
}
