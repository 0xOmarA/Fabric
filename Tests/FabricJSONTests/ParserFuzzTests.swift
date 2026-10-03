import FabricJSON
import Foundation
import Testing

extension FabricJSONSuite {
    /// The tape parser against Python's `json` over a fuzz corpus (DC 20.2).
    @Suite struct ParserFuzzTests {
        /// Parses each base64 line like Fabric's grammar (strict about grammar, lenient about content:
        /// control characters inside strings allowed, `NaN` and `Infinity` refused, invalid UTF-8 and lone
        /// surrogates replaced by U+FFFD) and compares the value with Fabric's materialisation, given on a
        /// second file as `E` (grammar error) or base64 of Fabric's compact encoding. Prints one line per
        /// disagreement and a summary line `ok <valid> <errors>`.
        private static let pythonOracle = """
            import base64, json, sys

            def reject(constant):
                raise ValueError(constant)

            def repair(value):
                if isinstance(value, str):
                    return ''.join('\\ufffd' if 0xD800 <= ord(c) <= 0xDFFF else c for c in value)
                if isinstance(value, list):
                    return [repair(v) for v in value]
                if isinstance(value, dict):
                    return {repair(k): repair(v) for k, v in value.items()}
                return value

            def parse(data):
                text = data.decode('utf-8', 'replace')
                return repair(json.loads(text, strict=False, parse_constant=reject))

            problems, valid, errors = [], 0, 0
            with open(sys.argv[1]) as corpus, open(sys.argv[2]) as fabric:
                for number, (line, answer) in enumerate(zip(corpus, fabric)):
                    data = base64.b64decode(line.strip())
                    answer = answer.strip()
                    try:
                        expected = parse(data)
                    except (ValueError, RecursionError):
                        expected = None
                    if expected is None:
                        errors += 1
                        if answer != 'E':
                            problems.append(f'{number}: python refused, fabric accepted')
                        continue
                    valid += 1
                    if answer == 'E':
                        problems.append(f'{number}: python accepted, fabric refused')
                        continue
                    produced = parse(base64.b64decode(answer))
                    if produced != expected:
                        problems.append(f'{number}: values differ')
            for problem in problems:
                print(problem)
            print(f'ok {valid} {errors}')
            """

        /// One poisoned item of an array, and which kind of poison it carries.
        private struct Item: JSONDecodable, Equatable {
            /// The item's identifier.
            let id: Int64
            /// The item's text.
            let body: String

            /// Decodes `{"id": <int>, "body": <string>}`.
            init(json: JSONView) throws(JSONDecodingError) {
                id = try json.decode(Int64.self, at: "id")
                body = try json.decode(String.self, at: "body")
            }
        }

        /// The documents of the fuzz corpus: valid texts, texts with content defects, broken grammar.
        private func corpus() -> [[UInt8]] {
            var source = JSONCorpus(seed: 0xF022)
            let valid = (0..<800).map { _ in
                let value = source.object(maxDepth: 4)
                return source.text(of: value)
            }
            let poisoned = (0..<800).map { index in poisonedArray(index: index, source: &source) }
            let broken = valid.prefix(600).enumerated().map { index, text in breakGrammar(text, index: index, source: &source) }
            return valid + poisoned + broken + Self.handwrittenBroken.map { Array($0.utf8) } + Self.handwrittenDefects
        }

        /// An array of items where item 3 carries a content defect or a type error.
        private func poisonedArray(index: Int, source: inout JSONCorpus) -> [UInt8] {
            let items = (0..<8).map { position -> [UInt8] in
                guard position == 3 else {
                    return Array(#"{"id":\#(position),"body":"item \#(position)"}"#.utf8)
                }
                switch index % 6 {
                case 0: return Array(#"{"id":3,"body":"lone \ud800 surrogate"}"#.utf8)
                case 1: return Array(#"{"id":3,"body":"bad "#.utf8) + [0xFF, 0xC0, 0xAF, 0xED, 0xA0, 0x80] + Array(#" utf8"}"#.utf8)
                case 2: return Array(#"{"id":3,"body":"first","body":"second"}"#.utf8)
                case 3: return Array(#"{"id":"three","body":"wrong type"}"#.utf8)
                case 4: return Array("{\"id\":3,\"body\":\"raw \u{01}\u{1F}\ttabs\"}".utf8)
                default: return Array(#"{"body":"missing id"}"#.utf8)
                }
            }
            return Array("[".utf8) + items.joined(separator: Array(",".utf8)) + Array("]".utf8)
        }

        /// A broken copy of a valid text: truncated, a byte inserted, a byte removed or a byte replaced.
        private func breakGrammar(_ text: [UInt8], index: Int, source: inout JSONCorpus) -> [UInt8] {
            let position = source.integer(in: 0...max(text.count - 1, 0))
            let noise: [UInt8] = [0x01, UInt8(ascii: ","), UInt8(ascii: "]"), UInt8(ascii: "}"), UInt8(ascii: "\""), UInt8(ascii: "x"), 0xFF]
            let byte = noise[source.integer(in: 0...(noise.count - 1))]
            switch index % 4 {
            case 0: return Array(text.prefix(position))
            case 1: return Array(text.prefix(position)) + [byte] + Array(text.dropFirst(position))
            case 2: return Array(text.prefix(position)) + Array(text.dropFirst(position + 1))
            default: return Array(text.prefix(position)) + [byte] + Array(text.dropFirst(position + 1))
            }
        }

        /// Hand-written grammar violations.
        private static let handwrittenBroken = [
            "", "   ", "NaN", "Infinity", "-Infinity", "[NaN]", #"{"a":NaN}"#, "[1,]", #"{"a":1,}"#, "01", "-", "1.",
            "1e", ".5", "+1", "'a'", #"{'a':1}"#, "[1 2]", #"{"a" 1}"#, #"{"a":}"#, "[\u{01}]", "\u{FEFF}{}", #""\x""#,
            #""\u12G4""#, #""abc"#, "[[[]]", "{}}", "tru", "nul", "truex", "[1]x", "\"\\", "{\"a\":1 \"b\":2}",
        ]

        /// Hand-written content defects that must parse.
        private static let handwrittenDefects: [[UInt8]] = [
            Array(#""\udc00\ud800""#.utf8), Array(#""\ud83d\ude00""#.utf8), [0x22, 0xE2, 0x82, 0x22],
            [0x22, 0xF4, 0x90, 0x80, 0x80, 0x22], [0x22, 0xC2, 0x22], Array(#"{"a":1,"a":2,"\u0061":3}"#.utf8),
            Array("\"tab\tand\u{0}nul\"".utf8),
        ]

        /// Fabric's answer per document: `E`, or base64 of the compact encoding of its materialised value.
        private func fabricAnswers(_ documents: [[UInt8]]) -> String {
            documents.map { document in
                guard let parsed = try? JSONDocument.parse(document), let value = try? parsed.root.value() else {
                    return "E"
                }
                return Data(value.encoded()).base64EncodedString()
            }.joined(separator: "\n") + "\n"
        }

        /// Third-party oracle: Python's `json` (venv). Same values for every document Python accepts, an
        /// error exactly where Python finds broken grammar; and, inside each poisoned array, the defect
        /// stays in its own item.
        @Test func poisonedDocumentFailsOnlyOnGrammar() throws {
            // Arrange
            let documents = corpus()
            let scratch = try Support.scratchDirectory()
            defer { try? FileManager.default.removeItem(at: scratch) }
            let corpusURL = scratch.appending(path: "corpus.b64")
            let answersURL = scratch.appending(path: "fabric.txt")
            try Support.writeBase64Lines(documents, to: corpusURL)

            // Act
            try fabricAnswers(documents).write(to: answersURL, atomically: true, encoding: .utf8)
            let python = try Support.runPython(
                Self.pythonOracle, arguments: [corpusURL.path(percentEncoded: false), answersURL.path(percentEncoded: false)])
            let poisoned = try documents[800..<1_600].map { try JSONDocument.parse($0).root.decodeEach(Item.self) }

            // Assert
            #expect(python.status == 0, "\(python.standardError)")
            let report = String(decoding: python.standardOutput, as: UTF8.self).split(separator: "\n").map(String.init)
            #expect(report.count == 1, "disagreements: \(report.prefix(10))")
            let summary = report.last?.split(separator: " ") ?? []
            #expect(summary.first == "ok")
            #expect(summary.count == 3 && (Int(summary[2]) ?? 0) > 400, "too few grammar errors: \(summary)")
            for (index, items) in poisoned.enumerated() {
                let cleanIds = items.enumerated().compactMap { position, item -> Int64? in
                    guard position != 3, case .valid(let value, _) = item else {
                        return nil
                    }
                    return value.id
                }
                #expect(cleanIds == [0, 1, 2, 4, 5, 6, 7])
                let poisonIsMalformed: Bool
                switch items[3] {
                case .malformed: poisonIsMalformed = true
                case .valid, .unrecognized: poisonIsMalformed = false
                }
                #expect(poisonIsMalformed == (index % 6 == 3 || index % 6 == 5))
            }
        }
    }
}
