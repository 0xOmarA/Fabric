import FabricCore
import FabricSearch
import FabricTestScratchTesting
import Foundation
import Testing

/// Query parsing, matching and order end to end (DC 14.5, SEARCH-03): a corpus is indexed through the projection, and
/// every query's results, in order, must equal what an independent Python implementation of the documented semantics
/// computes (NFKC, `casefold`, combining marks removed, whitespace collapsed; whitespace-separated terms with paired
/// double quotes as phrases; a term of three or more characters matches at a word's beginning, a quoted phrase and a
/// term of one or two characters as whole words, a term of a script without spaces as a character sequence; the
/// messages in which every term is whole first, then the rest, each newest first; a query none of whose terms yields
/// an index token has no results, because Fabric never scans every document).
///
/// Spec statements (docs/research/search-spec-proposal.md): M9 (never the inside of a word), M17 (one or two letters
/// whole words only), M20 (Chinese and Japanese anywhere in a run), M22 (Hangul at a word's beginning), M24; the
/// interim order of the search brief's O1 (whole words first, then word beginnings, until the engine has word forms).
///
/// Mistakes caught: the old substring rule ("search" finding "research", "ain" finding "spain", "장입" inside
/// "문장입니다"), the two groups in the wrong order or merged by time, a phrase matching inside a longer word, a script
/// without spaces refused inside a run of its characters.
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
        ("search", "the search works"), ("research", "research notes"), ("searching", "still Searching for it"),
        ("snake", "call snake_case_name here"), ("ticket", "merged PR-1234 today"), ("worldwide", "hello worldwide"),
        ("thai", "เรียนภาษาไทย"), ("school", "대학교 학교에서"), ("cjkLatin", "東京api docs"), ("mention", "ping @alice:matrix.org now"),
    ]

    /// The queries, each a different parsing or matching rule.
    static let queries = [
        "\"hello world\"", "hello world", "10:30", "a:b", "NEAR(foo", "foo*", "OR", "AND NOT", "\"quoted", "c++", "東京", "部",
        "部屋", "広い", "한국어", "привет", "CAFÉ", "cafe", "societe", "naive resume", "file", "abc", "strasse", "rain spain",
        "-minus", "column:filter", "so", "soo", "matrix.org/docs", "🎉", "部屋42", "b c", "\"in spain\"", "x", "\"\"", "   ",
        "search", "searc", "\"search\"", "ain", "earch", "case", "snake_case", "1234", "pr-1234", "\"hello world\" world",
        "world", "ษาไท", "api", "alice", "@alice", "lice", "s", "se", "문장", "장입", "학교",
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
                .map { String($0.event.rawValue.dropFirst()) }
        }
        let accountWide = try await store.searchAll("\"hello world\"").map { String($0.event.rawValue.dropFirst()) }.sorted()

        // Assert
        for query in Self.queries {
            #expect(actual[query] == expected[query], "query \(query.debugDescription)")
        }
        #expect(expected["\"hello world\""] == ["quoted"])
        #expect(expected["部"] == ["mixed", "tokyo"])
        #expect(expected["search"] == ["search", "searching"])
        #expect(expected["ain"] == [])
        #expect(expected["ษาไท"] == ["thai"])
        #expect(expected["api"] == ["cjkLatin"])
        #expect(expected["문장"] == ["korean"])
        #expect(expected["장입"] == [])
        #expect(expected["학교"] == ["school"])
        #expect(expected["world"] == ["hello", "quoted", "worldwide"])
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

        def hangul(c):
            o = ord(c)
            return any(a <= o <= b for a, b in [(0x1100, 0x11FF), (0x3130, 0x318F), (0xA960, 0xA97F), (0xAC00, 0xD7FF)])

        def unspaced(c):
            o = ord(c)
            return (cjk(c) and not hangul(c)) or any(a <= o <= b for a, b in [(0x0E00, 0x0E7F), (0x0E80, 0x0EFF), (0x1000, 0x109F), (0x1780, 0x17FF)])

        def plannable(t):
            return len(t) >= 3 or all(cjk(c) for c in t) or bool(words(t))

        def kind(t, quoted):
            if all(cjk(c) and not hangul(c) for c in t) or (len(t) >= 3 and any(unspaced(c) for c in t)):
                return "sequence"
            if quoted:
                return "whole"
            if len(t) >= 3 or any(hangul(c) for c in t):
                return "beginning"
            return "whole"

        def opens(doc, i, t, generous):
            if i == 0 or not wordchar(t[0]):
                return True
            return not wordchar(doc[i - 1]) or (generous and unspaced(doc[i - 1]))

        def closes(doc, j, t):
            return j == len(doc) or not wordchar(t[-1]) or not wordchar(doc[j])

        def found(doc, t, quoted):
            # "whole", "beginning" or None: the best occurrence of t in doc under its kind.
            k = kind(t, quoted)
            best = None
            for i in range(len(doc) - len(t) + 1):
                if doc[i:i + len(t)] != t:
                    continue
                if k == "sequence" or (opens(doc, i, t, False) and closes(doc, i + len(t), t)):
                    return "whole"
                if k == "beginning" and opens(doc, i, t, True):
                    best = "beginning"
            return best

        def parse(q):
            raw, cur, phrase = [], "", False
            for i, c in enumerate(q):
                if c == '"' and (phrase or '"' in q[i + 1:]):
                    raw.append((cur, phrase)); cur = ""; phrase = not phrase
                elif c.isspace() and not phrase:
                    raw.append((cur, False)); cur = ""
                else:
                    cur += c
            raw.append((cur, False))
            out = []
            for t, quoted in raw:
                n = norm(t)
                if n and (n, quoted) not in out:
                    out.append((n, quoted))
            return out

        data = json.load(sys.stdin)
        docs = [(d["name"], norm(d["body"])) for d in data["corpus"]]
        answer = {}
        for q in data["queries"]:
            ts = parse(q)
            answerable = any(plannable(t) for t, _ in ts)
            whole, beginning = [], []
            for name, doc in reversed(docs):
                if not answerable or not ts:
                    continue
                kinds = [found(doc, t, quoted) for t, quoted in ts]
                if None in kinds:
                    continue
                (whole if all(k == "whole" for k in kinds) else beginning).append(name)
            answer[q] = whole + beginning
        json.dump(answer, sys.stdout)
        """#
}
