import FabricCore
import FabricSearch
import FabricTestScratchTesting
import Foundation
import Testing

/// Query parsing and matching end to end (DC 14.5, SEARCH-03): a corpus is indexed through the projection, and
/// every query's result set must equal what an independent Python implementation of the documented semantics
/// computes (NFKC, `casefold`, combining marks removed, whitespace collapsed; whitespace-separated terms with
/// paired double quotes as phrases; terms of three or more characters and one- or two-character CJK terms as
/// substrings, other short terms as whole words; a query none of whose terms yields an index token has no
/// results, because Fabric never scans every document).
@Suite(.serialized, .scratchDirectory)
struct QueryCorpusTests {
    /// The corpus: quotes, colons, FTS5 operators, CJK, Hangul, Cyrillic, case, diacritics, compatibility forms.
    static let corpus: [(name: String, body: String)] = [
        ("time", "Meet at 10:30 in Café Société"), ("cpp", "c++20 is finally out"), ("ratio", "the a:b ratio is 3:1"),
        ("near", "NEAR(foo bar) is FTS syntax"), ("star", "foo* wildcard never expands"), ("quoted", "she said \"hello world\" twice"),
        ("hello", "hello there, world"), ("ops", "OR AND NOT are just words"), ("tokyo", "東京の部屋は広い"),
        ("japanese", "日本語のテキストです"), ("korean", "한국어 문장입니다"), ("russian", "ПРИВЕТ мир"),
        ("french", "naïve façade résumé"), ("german", "Die Straße ist lang"), ("ligature", "the ﬁle is ready"),
        ("wide", "ＡＢＣ full width"), ("spain", "the rain in spain"), ("minus", "-minus sign leads"),
        ("column", "column:filter stays text"), ("so", "so it goes"), ("soon", "see you soon"), ("url", "see https://matrix.org/docs now"),
        ("emoji", "party time 🎉 tonight"), ("mixed", "Room部屋42 mixed"), ("single", "a b c d"),
    ]

    /// The queries, each a different parsing or matching rule.
    static let queries = [
        "\"hello world\"", "hello world", "10:30", "a:b", "NEAR(foo", "foo*", "OR", "AND NOT", "\"quoted", "c++", "東京", "部",
        "部屋", "広い", "한국어", "привет", "CAFÉ", "cafe", "societe", "naive resume", "file", "abc", "strasse", "rain spain",
        "-minus", "column:filter", "so", "soo", "matrix.org/docs", "🎉", "部屋42", "b c", "\"in spain\"", "x", "\"\"", "   ",
    ]

    /// Fabric's result set of every query equals the Python oracle's (SEARCH-03); a room scope narrows results to
    /// that room only.
    @Test func queryCorpusQuotesColonsOperatorsCjkCaseDiacritics() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("corpus")
        let other = TestIDs.room("other")
        let events = Self.corpus.enumerated().map { index, item in TestEvent.text(item.name, item.body, at: Int64(1_000 + index)) }
        try await store.store(events, in: room)
        try await store.store([TestEvent.text("elsewhere", "hello world elsewhere", at: 5_000)], in: other)
        let expected = try Self.oracle()

        // Act
        var actual: [String: [String]] = [:]
        for query in Self.queries {
            actual[query] = try await store.searchAll(query, scope: .rooms(SearchRooms(single: room)))
                .map { String($0.event.rawValue.dropFirst()) }.sorted()
        }
        let accountWide = try await store.searchAll("\"hello world\"").map { String($0.event.rawValue.dropFirst()) }.sorted()

        // Assert
        for query in Self.queries {
            #expect(actual[query] == expected[query], "query \(query.debugDescription)")
        }
        #expect(expected["\"hello world\""] == ["quoted"])
        #expect(expected["部"] == ["mixed", "tokyo"])
        #expect(accountWide == ["elsewhere", "quoted"])
        await store.close()
    }

    /// The oracle's result sets.
    static func oracle() throws -> [String: [String]] {
        let input = try JSONSerialization.data(withJSONObject: [
            "corpus": corpus.map { ["name": $0.name, "body": $0.body] }, "queries": queries,
        ])
        let output = try PythonOracle.run(oracleScript, input: input)
        guard let answer = try JSONSerialization.jsonObject(with: output) as? [String: [String]] else {
            throw PythonOracleError.failed("unexpected oracle output")
        }
        return answer
    }

    /// The documented semantics, written independently in Python.
    static let oracleScript = #"""
        import json, sys, unicodedata

        def norm(s):
            s = unicodedata.normalize("NFKC", s).casefold()
            s = "".join(c for c in unicodedata.normalize("NFD", s) if unicodedata.category(c) != "Mn")
            return " ".join(unicodedata.normalize("NFC", s).split())

        def cjk(c):
            o = ord(c)
            return any(a <= o <= b for a, b in [(0x3040, 0x30FF), (0x31F0, 0x31FF), (0x3400, 0x4DBF), (0x4E00, 0x9FFF),
                (0xF900, 0xFAFF), (0x20000, 0x323AF), (0x1100, 0x11FF), (0xA960, 0xA97F), (0xAC00, 0xD7FF)])

        def wordchar(c):
            cat = unicodedata.category(c)
            return cat[0] in "LNM" or cat == "Co"

        def words(s):
            out, cur = [], ""
            for c in s:
                if wordchar(c):
                    cur += c
                elif cur:
                    out.append(cur); cur = ""
            if cur:
                out.append(cur)
            return out

        def terms(q):
            raw, cur, phrase = [], "", False
            for i, c in enumerate(q):
                if c == '"' and (phrase or '"' in q[i + 1:]):
                    raw.append(cur); cur = ""; phrase = not phrase
                elif c.isspace() and not phrase:
                    raw.append(cur); cur = ""
                else:
                    cur += c
            raw.append(cur)
            out = []
            for t in raw:
                n = norm(t)
                if n and n not in out:
                    out.append(n)
            return out

        def plannable(t):
            return len(t) >= 3 or all(cjk(c) for c in t) or bool(words(t))

        def matches(doc, t):
            if t not in doc:
                return False
            if len(t) >= 3 or all(cjk(c) for c in t):
                return True
            return all(w in words(doc) for w in words(t))

        data = json.load(sys.stdin)
        docs = [(d["name"], norm(d["body"])) for d in data["corpus"]]
        answer = {}
        for q in data["queries"]:
            ts = terms(q)
            answerable = any(plannable(t) for t in ts)
            answer[q] = sorted(name for name, doc in docs if answerable and all(matches(doc, t) for t in ts))
        json.dump(answer, sys.stdout)
        """#
}
