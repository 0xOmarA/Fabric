import FabricJSON
import FabricTestScratch
import Foundation
import Testing

extension FabricJSONSuite {
    /// Canonical JSON against the specification's own Python definition and its examples.
    @Suite struct CanonicalJSONTests {
        /// The specification's `canonical_json` (appendices), applied to each base64 line of a file.
        private static let pythonCanonical = """
            import base64, json, sys

            def canonical_json(value):
                return json.dumps(value, ensure_ascii=False, separators=(',', ':'), sort_keys=True).encode('UTF-8')

            with open(sys.argv[1]) as lines:
                for line in lines:
                    value = json.loads(base64.b64decode(line.strip()).decode('utf-8'))
                    sys.stdout.write(base64.b64encode(canonical_json(value)).decode('ascii') + '\\n')
            """

        /// Canonical bytes of a JSON text, strict as signature verification is.
        private func canonical(_ text: String) throws -> String {
            let bytes = try CanonicalJSON.encode(try JSONDocument.parse(Array(text.utf8)).root, strictness: .strict)
            return String(decoding: bytes, as: UTF8.self)
        }

        /// The number of random objects compared with the Python counterpart.
        static let corpusSize = 10_000
        /// The shards the objects run in, each a case of its own with one Python process.
        static let corpusShards = 8

        /// Third-party oracle: the Python counterpart's `json` module running the specification's
        /// `canonical_json` over the same texts, for all 10,000 random objects, a shard of 1,250 per case; each
        /// object is generated from the corpus seed and its own index.
        @Test(arguments: 0..<CanonicalJSONTests.corpusShards) func canonicalJsonMatchesPythonOn10000Objects(shard: Int) throws {
            // Arrange
            let length = Self.corpusSize / Self.corpusShards
            let indices = (shard * length)..<((shard + 1) * length)
            let texts = indices.map { index in
                var corpus = JSONCorpus(seed: 0xC0FFEE, item: index)
                let value = corpus.object(maxDepth: 4)
                return corpus.text(of: value)
            }
            let scratch = try TestScratch.newFolder(named: "json")
            let input = scratch.appending(path: "corpus.b64")
            try Support.writeBase64Lines(texts, to: input)

            // Act
            let fabric = try texts.map { try CanonicalJSON.encode(try JSONDocument.parse($0).root, strictness: .strict) }
            let python = try Support.runPython(Self.pythonCanonical, arguments: [input.path(percentEncoded: false)])

            // Assert
            #expect(python.status == 0, "\(python.standardError)")
            let expected = String(decoding: python.standardOutput, as: UTF8.self).split(separator: "\n")
                .map { Data(base64Encoded: String($0)).map { [UInt8]($0) } ?? [] }
            #expect(expected.count == length)
            #expect(length * Self.corpusShards == Self.corpusSize)
            let mismatches = zip(indices, zip(fabric, expected)).filter { $0.1.0 != $0.1.1 }.map(\.0)
            #expect(mismatches.isEmpty, "first mismatching documents: \(mismatches.prefix(5))")
        }

        /// The canonical JSON examples printed in the specification's appendices produce exactly their
        /// printed canonical forms.
        @Test func specificationExamplesProduceTheirCanonicalForms() throws {
            // Arrange
            let examples: [(String, String)] = [
                ("{}", "{}"),
                ("{\n    \"one\": 1,\n    \"two\": \"Two\"\n}", #"{"one":1,"two":"Two"}"#),
                ("{\n    \"b\": \"2\",\n    \"a\": \"1\"\n}", #"{"a":"1","b":"2"}"#),
                (#"{"b":"2","a":"1"}"#, #"{"a":"1","b":"2"}"#),
                (
                    #"{"auth":{"success":true,"mxid":"@john.doe:example.com","profile":{"display_name":"John Doe","three_pids":[{"medium":"email","address":"john.doe@example.org"},{"medium":"msisdn","address":"123456789"}]}}}"#,
                    #"{"auth":{"mxid":"@john.doe:example.com","profile":{"display_name":"John Doe","three_pids":[{"address":"john.doe@example.org","medium":"email"},{"address":"123456789","medium":"msisdn"}]},"success":true}}"#
                ),
                (#"{"a": "日本語"}"#, #"{"a":"日本語"}"#),
                (#"{"本": 2, "日": 1}"#, #"{"日":1,"本":2}"#),
                (#"{"a": "\u65E5"}"#, #"{"a":"日"}"#),
                (#"{"a": null}"#, #"{"a":null}"#),
                (#"{"a": -0, "b": 1e10}"#, #"{"a":0,"b":10000000000}"#),
            ]

            // Act
            let produced = try examples.map { try canonical($0.0) }

            // Assert
            #expect(produced == examples.map(\.1))
        }

        /// Canonical JSON allows only integers in [-(2^53)+1, (2^53)-1] (spec appendices): integers beyond
        /// the range and numbers with a fractional part are refused with their original text instead of being
        /// rounded, while an integral spelling such as `12.50e1` canonicalises to `125`.
        @Test func numbersOutsideTheIntegerRangeOrWithFractionsAreRefused() throws {
            // Arrange
            let inputs = ["9007199254740992", "-9007199254740992", "1.5", "1e400", "12.5e0"]

            // Act
            let errors = inputs.map { input -> CanonicalJSONError? in
                do {
                    _ = try canonical(input)
                    return nil
                } catch {
                    return error as? CanonicalJSONError
                }
            }

            // Assert
            #expect(
                errors == [
                    .numberOutOfRange("9007199254740992"), .numberOutOfRange("-9007199254740992"), .numberNotInteger("1.5"),
                    .numberOutOfRange("1e400"), .numberNotInteger("12.5e0"),
                ])
            #expect(try canonical("9007199254740991") == "9007199254740991")
            #expect(try canonical("-9007199254740991") == "-9007199254740991")
            #expect(try canonical("12.50e1") == "125")
            #expect(try canonical("-0.0") == "0")
        }

        /// Signature checks run in strict mode, where a duplicate key or a repaired string makes the bytes
        /// ambiguous and is refused; lenient mode, used for display, keeps the last value of a duplicated
        /// key.
        @Test func strictModeRefusesDuplicateKeysAndRepairedStringsWhileLenientKeepsLastValue() throws {
            // Arrange
            let duplicated = try JSONDocument.parse(Array(#"{"a":1,"b":2,"a":3}"#.utf8)).root
            let repaired = try JSONDocument.parse(Array(#"{"a":"\ud800"}"#.utf8)).root

            // Act
            let strictDuplicate = Result { try CanonicalJSON.encode(duplicated, strictness: .strict) }
            let strictRepaired = Result { try CanonicalJSON.encode(repaired, strictness: .strict) }
            let lenient = try CanonicalJSON.encode(duplicated, strictness: .lenient)

            // Assert
            #expect(throws: CanonicalJSONError.duplicateKey("a")) { try strictDuplicate.get() }
            #expect(throws: CanonicalJSONError.repairedString) { try strictRepaired.get() }
            #expect(String(decoding: lenient, as: UTF8.self) == #"{"a":3,"b":2}"#)
        }

        /// Signing and verification canonicalise the received bytes without the top-level `signatures` and
        /// `unsigned` members only, keeping unknown fields and nested members with those names, so signatures
        /// cover what the sender signed.
        @Test func signedObjectIsCanonicalisedWithoutSignaturesAndUnsignedFromOriginalBytes() throws {
            // Arrange
            let text = #"{"unsigned":{"age":5},"z":{"signatures":1},"signatures":{"s":{"k":"v"}},"content":{"x-unknown":true,"body":"hi"}}"#
            let view = try JSONDocument.parse(Array(text.utf8)).root

            // Act
            let bytes = try CanonicalJSON.encode(view, strictness: .strict, excludingTopLevelKeys: ["signatures", "unsigned"])

            // Assert
            #expect(String(decoding: bytes, as: UTF8.self) == #"{"content":{"body":"hi","x-unknown":true},"z":{"signatures":1}}"#)
        }
    }
}
