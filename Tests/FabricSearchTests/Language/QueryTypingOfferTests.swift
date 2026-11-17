import Foundation
import Testing

@testable import FabricSearch

/// What the suggestions panel may offer while typing (search spec 2.4, S2 to S9), given the text and the caret.
/// The present is Monday 2026-11-16 in Los Angeles.
struct QueryTypingOfferTests {
    /// The offers for `text` with the caret at its end, or at `caret`.
    private static func offers(_ text: String, caret: Int? = nil) throws -> QueryTypingOffers {
        QueryTypingOffers.at(caret: caret ?? text.utf16.count, in: text, dates: try LanguageFixture.context())
    }

    /// Q17: a focused field holding nothing (or only spaces) offers the five modifier hints, in order; any text
    /// offers none. Fails if the hints are missing, reordered, or shown over typed text.
    @Test func emptyFieldOffersTheModifierHints() throws {
        // Arrange
        let texts = ["", "   ", "a"]

        // Act
        let hints = try texts.map { try Self.offers($0).hints }

        // Assert
        #expect(hints == [[.from, .in, .has, .before, .mentions], [.from, .in, .has, .before, .mentions], []])
    }

    /// Q16, S6: a word of two letters or more that begins a modifier's name, the caret at its end, offers the
    /// modifier; choosing it writes `name:` over the word, keeping a `-`. Fails if one letter offers modifiers, if
    /// the caret inside a word offers them, or if the completion drops the minus.
    @Test func beginningOfAModifierNameOffersIt() throws {
        // Arrange
        let cases: [(String, Int?)] = [("fr", nil), ("-fr", nil), ("budget wi", nil), ("f", nil), ("ha", nil), ("frogs", 2), ("IN", nil)]

        // Act
        let offers = try cases.map { try Self.offers($0.0, caret: $0.1).modifierNames }

        // Assert
        #expect(offers.map { $0.map(\.modifier) } == [[.from], [.from], [.with], [], [.has, .hasmy], [], [.in]])
        #expect(offers[1].first?.completion.applied(to: "-fr").text == "-from:")
        #expect(offers[2].first?.completion.applied(to: "budget wi").text == "budget with:")
        #expect(offers[2].first?.completion.applied(to: "budget wi").caret == 12)
    }

    /// Q15, S5: at a modifier and its colon, the panel gets the value typed so far (unquoted) and the value's
    /// stretch; a chosen person is written as a user ID or a quoted name with a space after. Fails if the value
    /// keeps its opening quote, the completion leaves the old value or the quote, or no space follows.
    @Test func atAModifierItsValueIsOffered() throws {
        // Arrange
        let texts = ["from:", "budget from:Av", #"from:"Ava Ch"#, "-mentions:an"]

        // Act
        let values = try texts.map { try Self.offers($0).values }

        // Assert
        #expect(values.map { $0?.modifier } == [.from, .from, .from, .mentions])
        #expect(values.map { $0?.typed } == ["", "Av", "Ava Ch", "an"])
        #expect(values[0]?.valueSpan == QueryTextSpan(start: 5, end: 5))
        #expect(values[2]?.completion(writingPerson: .name("Ava Chen"))?.applied(to: texts[2]).text == #"from:"Ava Chen" "#)
        #expect(values[1]?.completion(writingPerson: .userID("@ava:example.org"))?.applied(to: texts[1]).text == "budget from:@ava:example.org ")
        #expect(values[3]?.excluded == true)
        #expect(values[3]?.completion(writingPerson: .userID("@ann:example.org"))?.applied(to: texts[3]).text == "-mentions:@ann:example.org ")
        #expect(values[0]?.completion(writingConversation: .alias("#a")) == nil)
    }

    /// Q15: `has:`, `is:` and `type:` offer their fixed values, filtered by what was typed without case. Fails if
    /// a value of the table is missing or the filter matches inside a value.
    @Test func fixedValuesAreOfferedAndFiltered() throws {
        // Arrange
        let texts = ["has:", "has:IM", "-has:li", "is:", "type:p", "has:ink"]

        // Act
        let choices = try texts.map { try Self.offers($0).values?.choices ?? [] }

        // Assert
        #expect(choices[0].map(\.kind) == [.link, .file, .image, .video, .audio, .poll, .location, .pin, .reaction].map(ValueChoiceKind.has))
        #expect(choices[1].map(\.kind) == [.has(.image)])
        #expect(choices[2].first?.completion.applied(to: "-has:li").text == "-has:link ")
        #expect(choices[3].map(\.kind) == [.state(.thread), .state(.dm)])
        #expect(choices[4].map(\.kind) == [.fileKind(.pdfs), .fileKind(.presentations)])
        #expect(choices[5].isEmpty)
    }

    /// Q15: a date modifier offers Today, Yesterday, Last 7 days (written as `after:` the day seven days ago, which
    /// O2 makes today and the six days before) and the last six months, this one first. Fails if "Last 7 days"
    /// is written with the wrong day (eight days kept, or six) or the months skip the current one.
    @Test func dateModifiersOfferDaysAndMonths() throws {
        // Arrange
        let texts = ["before:", "on:to"]

        // Act
        let choices = try texts.map { try Self.offers($0).values?.choices ?? [] }

        // Assert
        #expect(choices[0].map(\.kind) == [
            .today, .yesterday, .lastSevenDays, .month(year: 2026, month: 11), .month(year: 2026, month: 10),
            .month(year: 2026, month: 9), .month(year: 2026, month: 8), .month(year: 2026, month: 7), .month(year: 2026, month: 6),
        ])
        let week = choices[0][2].completion.applied(to: "before:").text
        #expect(week == "after:2026-11-09 ")
        let kept = Clause.onlyFilter(of: try LanguageFixture.parse(week))?.timeBounds?.notBefore
        #expect(kept == (try LanguageFixture.instant("2026-11-10T00:00:00-08:00")))
        #expect(choices[0][4].completion.applied(to: "before:").text == "before:october ")
        #expect(choices[1].map(\.kind) == [.today])
    }

    /// Q13, S8, S9: a modifier Fabric does not have and a too-short prefix give their note for the clause at the
    /// caret. Fails if the sentence is missing or shown for another clause.
    @Test func unsupportedModifiersAndShortPrefixesGiveANote() throws {
        // Arrange
        let cases: [(String, Int?)] = [("to:", nil), ("is:saved", nil), ("bu*", nil), ("bu* budget", nil), ("creator:@a x", 3)]

        // Act
        let notes = try cases.map { try Self.offers($0.0, caret: $0.1).note }

        // Assert
        #expect(notes == [.unsupported(.to), .unsupported(.isSaved), .prefixTooShort, nil, .unsupported(.creator)])
    }

    /// M16, S3: the last word, the caret at its end and nothing after it, of three scalars or more (one in CJK),
    /// also matches beginnings in the panel; not with the caret elsewhere, a space after it, or two letters.
    /// Fails if `budget de` lists every word beginning with "de", or `dep` mid-text does.
    @Test func lastWordWhileTypingMatchesBeginnings() throws {
        // Arrange
        let cases: [(String, Int?)] = [
            ("budget dep", nil), ("budget de", nil), ("budget dep ", nil), ("dep budget", 3), ("検", nil), ("-dep", nil),
            ("budget deploy", 10),
        ]

        // Act
        let terms = try cases.map { try Self.offers($0.0, caret: $0.1).term }

        // Assert
        #expect(terms.map { $0?.text } == ["dep", "de", nil, "dep", "検", "dep", "deploy"])
        #expect(terms.map { $0?.matchesBeginnings } == [true, false, nil, false, true, true, false])
        #expect(terms[5]?.excluded == true && terms[5]?.span == QueryTextSpan(start: 0, end: 4))
    }
}
