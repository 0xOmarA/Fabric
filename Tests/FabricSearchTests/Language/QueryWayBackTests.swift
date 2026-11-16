import FabricCore
import FabricJSON
import Foundation
import Testing

@testable import FabricSearch

/// The way back from a structured query to text (Q9, S14): canonical text, the filter row's single-clause
/// edits, and the echo for programs.
struct QueryWayBackTests {
    /// The meanings a property test writes in place of a clause or appends.
    private static let replacements: [SearchClauseMeaning] = [
        Clause.word("budget"), Clause.word("x", excluded: true), Clause.prefix("deploy"), Clause.phrase("q3 plan"),
        Clause.filter(.from(.userID("@ann:example.org"))), Clause.filter(.from(.name("Ava Chen"))),
        Clause.filter(.from(.name("me"))), Clause.filter(.inConversation(.alias("#design-review:example.org")), excluded: true),
        Clause.filter(.has(.link)), Clause.filter(.fileType([.kind(.pdfs), .fileExtension("key")])),
    ]

    /// Q9: the canonical spelling of each form: modifier names in lowercase, values quoted only where the bare
    /// form would read otherwise, dates in ISO form or English names, one space between clauses. Fails if a name
    /// that reads as `me` or `@local` loses its quotes, or a local month name is written back untranslated.
    @Test func canonicalTextOfEachForm() throws {
        // Arrange
        let spanish = try LanguageFixture.context(
            months: ["enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre"])
        let texts = [
            #"FROM:"Ava Chen"  Deploy** during:noviembre"#, #"from:"me" from:"@alice" from:"Ava""#, "--x a  OR\nb",
            "on:2026-9-1 on:Mon before:someday", "“marketing report” \"abc", ##"has:"star x" in:"#general" type:.PDF,Images"##,
            "has::eyes: hasmy:👍 is:DM",
        ]

        // Act
        let canonical = texts.map { SearchQueryParser.parse($0, dates: spanish).canonicalText }

        // Assert
        #expect(canonical == [
            #"from:"Ava Chen" Deploy* during:november"#, #"from:"me" from:"@alice" from:Ava"#, "--x a OR b",
            "on:2026-09-01 on:monday before:someday", #""marketing report" "abc""#, ##"has:"star x" in:"#general" type:pdf,images"##,
            "has::eyes: hasmy:👍 is:dm",
        ])
    }

    /// Q9, property: for 3,000 random syntax-heavy texts, the canonical text parses to the same meaning, and its
    /// own canonical text is itself. Fails if any form is written so that it reads back as something else (a word
    /// as an operator, a name as `me`, a phrase merged with its neighbour).
    @Test func canonicalTextRoundTrips() throws {
        // Arrange
        let context = try LanguageFixture.context()
        let texts = LanguageFixture.randomTexts(count: 3_000, seed: 0xCA_2026)

        // Act
        let failures = texts.filter { text in
            let query = SearchQueryParser.parse(text, dates: context)
            let again = SearchQueryParser.parse(query.canonicalText, dates: context)
            return again.meaning != query.meaning || again.canonicalText != query.canonicalText
        }

        // Assert
        #expect(failures.isEmpty, "\(failures.prefix(5))")
    }

    /// S14: changing one clause rewrites only its stretch, keeping the person's spacing and spelling elsewhere.
    /// Fails if the edit re-spells the whole field from the canonical text.
    @Test func replacingAClauseKeepsTheRestAsTyped() throws {
        // Arrange
        let text = #"Budget  from:ann   "q3 plan" OR x"#
        let query = try LanguageFixture.parse(text)

        // Act
        let edit = query.replacingClause(at: SearchClauseIndex(group: 1, position: 0), with: Clause.filter(.from(.userID("@ann:example.org"))))
        let removed = query.removingClause(at: SearchClauseIndex(group: 2, position: 0))
        let appended = query.appending(Clause.filter(.has(.link)))

        // Assert
        #expect(edit?.text == #"Budget  from:@ann:example.org   "q3 plan" OR x"#)
        #expect(edit.map { $0.span.slice(of: $0.text) } == "from:@ann:example.org")
        #expect(removed?.text == #"Budget  from:ann   x"#)
        #expect(appended.text == #"Budget  from:ann   "q3 plan" OR x has:link"#)
    }

    /// S14 edges: an edit next to a clause glued to a closing quote adds a space so they stay apart; appending
    /// goes before a group that ends in an unclosed quote and before a trailing `OR` that joins nothing; removing a clause from
    /// an OR group takes its `OR`. Fails if an edit changes what another clause means.
    @Test func editsAtTheEdgesKeepOtherClausesMeaning() throws {
        // Arrange
        let glued = try LanguageFixture.parse(#""a"b"#)
        let unclosed = try LanguageFixture.parse(#"x "marketing rep"#)
        let trailing = try LanguageFixture.parse("a OR")
        let group = try LanguageFixture.parse("a OR b OR c")

        // Act
        let replaced = glued.replacingClause(at: SearchClauseIndex(group: 0, position: 0), with: Clause.word("z"))
        let closed = unclosed.appending(Clause.word("y"))
        let beforeOr = trailing.appending(Clause.word("y"))
        let first = group.removingClause(at: SearchClauseIndex(group: 0, position: 0))
        let middle = group.removingClause(at: SearchClauseIndex(group: 0, position: 1))

        // Assert
        #expect(replaced?.text == "z b")
        #expect(closed.text == #"x y "marketing rep"#)
        #expect(beforeOr.text == "a y OR")
        #expect(first?.text == "b OR c")
        #expect(middle?.text == "a OR c")
    }

    /// S14, property: over 1,500 random texts, replacing each clause in turn with a meaning, removing it, and
    /// appending a clause (a group of its own, where the edit says) each leave every other clause's meaning as it
    /// was, in order, and the text outside the edited
    /// stretch byte for byte (a space added only after a glued clause). Fails if an edit spills into a neighbour.
    @Test func singleClauseEditsTouchOnlyTheirClause() throws {
        // Arrange
        let context = try LanguageFixture.context()
        let texts = LanguageFixture.randomTexts(count: 1_500, seed: 0xED_2026)
        var failures: [String] = []

        // Act
        for (number, text) in texts.enumerated() {
            let query = SearchQueryParser.parse(text, dates: context)
            let meaning = query.meaning
            let replacement = Self.replacements[number % Self.replacements.count]
            for (index, clause) in query.indexedClauses {
                guard let edit = query.replacingClause(at: index, with: replacement),
                    let removal = query.removingClause(at: index)
                else {
                    failures.append("no edit: \(text)")
                    continue
                }
                var expected = meaning
                expected[index.group][index.position] = replacement
                let units = Array(text.utf16)
                let newUnits = Array(edit.text.utf16)
                let before = Array(units[..<clause.span.start]) == Array(newUnits[..<min(clause.span.start, newUnits.count)])
                let tail = Array(units[clause.span.end...])
                let after = newUnits.count >= tail.count && Array(newUnits.suffix(tail.count)) == tail
                if SearchQueryParser.parse(edit.text, dates: context).meaning != expected || !before || !after {
                    failures.append("replace \(index) in \(text) gave \(edit.text)")
                }
                var shorter = meaning
                shorter[index.group].remove(at: index.position)
                shorter.removeAll { $0.isEmpty }
                if SearchQueryParser.parse(removal.text, dates: context).meaning != shorter {
                    failures.append("remove \(index) in \(text) gave \(removal.text)")
                }
            }
            let appended = query.appending(replacement)
            let grown = SearchQueryParser.parse(appended.text, dates: context)
            let added = grown.groups.firstIndex { $0.span == appended.span }
            var rest = grown.meaning
            if let added {
                rest.remove(at: added)
            }
            if added.map({ grown.meaning[$0] }) != [replacement] || rest != meaning {
                failures.append("append to \(text) gave \(appended.text)")
            }
        }

        // Assert
        #expect(failures.isEmpty, "\(failures.prefix(5))")
    }

    /// For programs, `understood`: terms (beginnings with their star), phrases, excluded words and phrases,
    /// resolved filters with what they resolved to (a space as its conversations) and a date's instants,
    /// unresolved filters with the reason and candidates, OR groups apart, and the parser's notes, in stable
    /// field names. Fails if a field is renamed, an unresolved filter is listed as resolved, or a date's range is
    /// given in local time.
    @Test func echoForProgramsSaysHowTheQueryWasRead() async throws {
        // Arrange
        let query = try LanguageFixture.parse(
            #"deploy* -report "q3 plan" -"old plan" budget OR finance from:@ann -in:Engineering before:2026-11-16 from:"Avva" in:Standup bu*"#)

        // Act
        let echo = await query.resolved(by: try StandInSearchDirectory.sample()).echo
        let json = String(decoding: echo.json.encoded(), as: UTF8.self)

        // Assert
        #expect(json == """
            {"terms":["deploy*","bu*"],"phrases":["q3 plan"],"excluded":["report","old plan"],\
            "filters":[{"modifier":"from","value":"@ann","resolved_to":[{"id":"@ann:example.org","name":"Ann Lee"}]},\
            {"modifier":"in","value":"Engineering","excluded":true,"resolved_to":[{"id":"!api:example.org","name":"API"},\
            {"id":"!web:example.org","name":"Web"}]},{"modifier":"before","value":"2026-11-16","range":{"before":"2026-11-16T08:00:00Z"}}],\
            "unresolved":[{"modifier":"from","value":"Avva","reason":"not_found","candidates":[]},\
            {"modifier":"in","value":"Standup","reason":"ambiguous","candidates":[{"id":"!standup1:example.org","name":"Standup"},\
            {"id":"!standup2:example.org","name":"Standup"}]}],"either":[["budget","finance"]],\
            "notes":[{"code":"prefix_too_short","text":"bu*"}]}
            """)
    }
}
