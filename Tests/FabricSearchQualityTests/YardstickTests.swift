import FabricTestScratchTesting
import FabricTestSearchQuality
import Foundation
import Testing

/// The runs of the test process, each made once: the truth, and today's search, on the 10,000-message corpus.
enum SharedRuns {
    /// The truth engine's run.
    static let truth = ProcessOnce {
        let corpus = try await SharedCorpus.corpus(.small)
        return try await YardstickRun.measure(TruthEngine(corpus: corpus), on: corpus)
    }

    /// The truth engine's run on the planted messages alone.
    static let plantedTruth = ProcessOnce {
        let corpus = try await SharedCorpus.planted.value()
        return try await YardstickRun.measure(TruthEngine(corpus: corpus), on: corpus)
    }

    /// The starting weights' run on the everyday corpus.
    static let startingWeights = ProcessOnce {
        let corpus = try await SharedCorpus.corpus(.small)
        return try await YardstickRun.measure(StartingWeightsEngine(corpus: corpus), on: corpus)
    }

    /// Today's search's run.
    static let today = ProcessOnce {
        let corpus = try await SharedCorpus.corpus(.small)
        return try await YardstickRun.measure(try await TodaysSearch.make(corpus), on: corpus)
    }

    /// The order statements the question book's pairs name, as the tests' arguments list them.
    static let orderStatements = ["R4", "R5", "R6", "R7", "R8", "R9", "R10.1", "R10.2", "R10.3", "R10.4"]
}

/// The yardstick judges fairly: the truth keeps every rule and scores the ceiling, so a rule that fails an engine
/// fails it for the engine's fault, not the checker's.
@Suite(.scratchDirectory)
struct TruthEngineTests {
    /// Mistake: a rule checker stricter than the spec (a mark rule that refuses inflections, a paging rule that refuses
    /// ties). The truth breaks no hard rule.
    @Test(arguments: HardRule.allCases)
    func theTruthKeepsTheHardRule(_ rule: HardRule) async throws {
        // Arrange
        let run = try await SharedRuns.truth.value()

        // Act
        let violations = run.violations(of: rule)

        // Assert
        #expect(violations.isEmpty, "\(violations.prefix(5))")
    }

    /// Mistake: a pair whose order contradicts another pair, or a statement the arguments miss. The truth keeps every
    /// pair, and the arguments of the order tests list every statement the question book names.
    @Test func theTruthKeepsEveryOrderRule() async throws {
        // Arrange
        let run = try await SharedRuns.truth.value()

        // Act
        let violations = run.orderStatements.flatMap(run.orderViolations)

        // Assert
        #expect(Set(run.orderStatements) == Set(SharedRuns.orderStatements))
        #expect(violations.isEmpty, "\(violations.prefix(5))")
    }

    /// Mistake: a measure computed wrongly (a discount off by one, the ideal order not sorted). The truth scores 1 on
    /// every measure and gets every filter set exactly right.
    @Test func theTruthScoresTheCeiling() async throws {
        // Arrange
        let run = try await SharedRuns.truth.value()

        // Act
        let scores = run.scores()

        // Assert
        #expect(scores.questions >= 200)
        #expect(scores.successAtOne == 1)
        #expect(abs(scores.ndcgAtTen - 1) < 1e-9)
        #expect(scores.reciprocalRank == 1)
        #expect(scores.exactSets.right == scores.exactSets.of && scores.exactSets.of >= 70)
        #expect(scores.precisionAtFive > 0.3)
    }
}

/// The question book's order pairs follow from the spec's own starting weights (R10), not only from the book: an engine
/// that scores as R10 says, knowing nothing of the pairs, orders every pair as the book does.
@Suite(.scratchDirectory)
struct StartingWeightsTests {
    /// Mistake: a pair written against the spec (the "first" message scoring lower under R10), or two messages that
    /// differ in more than the named signal. Every pair of every statement holds under the starting weights.
    @Test(arguments: SharedRuns.orderStatements)
    func theStartingWeightsOrderThePairAsTheBookDoes(_ statement: String) async throws {
        // Arrange
        let run = try await SharedRuns.startingWeights.value()

        // Act
        let violations = run.orderViolations(of: statement)

        // Assert
        #expect(violations.isEmpty, "\(violations)")
    }
}

/// Deliberately worse engines score worse or break the rule named for them; if one did not, the yardstick would be
/// too weak there. They run on the planted messages alone (every trap is planted), a tenth of the everyday corpus's work.
@Suite(.scratchDirectory)
struct YardstickSensitivityTests {
    /// Each fault of `WorseEngine` against the truth: the rule named for it holds for the truth and breaks for the
    /// fault, or the score named for it drops.
    @Test(arguments: WorseEngine.Fault.allCases)
    func aWorseEngineIsCaught(_ fault: WorseEngine.Fault) async throws {
        // Arrange
        let corpus = try await SharedCorpus.planted.value()
        let truth = try await SharedRuns.plantedTruth.value()

        // Act
        let run = try await YardstickRun.measure(WorseEngine(corpus: corpus, fault: fault), on: corpus)

        // Assert
        let scores = run.scores()
        let best = truth.scores()
        switch fault {
        case .randomOrder:
            let ranked = corpus.queries.filter { !$0.queryClass.isFiltered }
            let rankedScores = Scores(ranked, in: run)
            #expect(rankedScores.ndcgAtTen < Scores(ranked, in: truth).ndcgAtTen - 0.1, "nDCG of the ranked questions \(rankedScores.ndcgAtTen)")
            #expect(scores.successAtOne < best.successAtOne - 0.2, "success \(scores.successAtOne)")
        case .newestFirst:
            #expect(scores.successAtOne < best.successAtOne - 0.2, "success \(scores.successAtOne)")
            #expect(!run.orderViolations(of: "R4").isEmpty)
            #expect(!run.orderViolations(of: "R5").isEmpty)
        case .substringMatching:
            #expect(!run.violations(of: .wholeWordsOnly).isEmpty)
            #expect(!run.violations(of: .forbiddenNeverReturned).isEmpty)
            #expect(!run.violations(of: .wholeWordAboveInsideWord).isEmpty)
            #expect(scores.ndcgAtTen < best.ndcgAtTen - 0.05, "nDCG \(scores.ndcgAtTen)")
        case .filterIgnored:
            #expect(!run.violations(of: .filterNeverLeaks).isEmpty)
            #expect(scores.exactSets.right < best.exactSets.right / 2, "exact \(scores.exactSets.right)")
        case .duplicateAcrossPages:
            #expect(!run.violations(of: .pagingExactlyOnce).isEmpty)
        case .marksShiftedByOne:
            #expect(!run.violations(of: .marksAreWhatMatched).isEmpty)
        case .editedWordsFound:
            #expect(!run.violations(of: .removedNeverFound).isEmpty)
        case .sortsDiffer:
            #expect(!run.violations(of: .sortsListTheSameMessages).isEmpty)
        case .sortsIgnored:
            #expect(!run.violations(of: .newestIsNewestFirst).isEmpty)
            #expect(!run.violations(of: .oldestIsOldestFirst).isEmpty)
        case .neverCorrects:
            #expect(!run.violations(of: .correctsWhenNothingIsFound).isEmpty)
        case .listsUnheld:
            #expect(!run.violations(of: .nothingUnheldIsListed).isEmpty)
        case .coverageSilent:
            #expect(!run.violations(of: .coverageNamesEveryIncompleteConversation).isEmpty)
        case .coverageVague:
            #expect(!run.violations(of: .coverageCountsAreExact).isEmpty)
            #expect(!run.violations(of: .coverageDateIsTheOldestHeld).isEmpty)
        case .datesInUTC:
            #expect(!run.violations(of: .datesAreReadInTheViewersTimeZone).isEmpty)
            #expect(!run.violations(of: .filterNeverLeaks).isEmpty)
        case .orAsWord:
            #expect(!run.violations(of: .orListsEitherSide).isEmpty)
        case .firstValueOnly:
            #expect(!run.violations(of: .repeatedModifiersCombine).isEmpty)
        case .mentionsAsText:
            #expect(!run.violations(of: .mentionPillsMatchTheirPerson).isEmpty)
            #expect(!run.violations(of: .filterNeverLeaks).isEmpty)
        case .correctsEverything:
            #expect(!run.violations(of: .correctionsStayInBounds).isEmpty)
            #expect(!run.violations(of: .termsBeyondBoundsMatchAsTyped).isEmpty)
            #expect(!run.violations(of: .typedFormIsNotMixedWithCorrections).isEmpty)
        case .unstableFirstPage:
            #expect(!run.violations(of: .sameQuerySameAnswer).isEmpty)
        case .rankedAmongNewestHundred:
            #expect(!run.violations(of: .bestOfAllMatches).isEmpty)
        }
    }
}

/// Today's search, judged. A rule today's search breaks is a known issue named here with what a person sees; the first
/// engine that keeps it makes the known issue fail ("known issue was not recorded"), and the mark is then removed.
@Suite(.scratchDirectory)
struct TodaysSearchTests {
    /// The rules and statements today's search breaks, with what a person sees.
    static let knownFailures: [String: String] = [
        "wholeWordsOnly":
            "a word also matches the beginning of longer words, listed after the whole words (the interim of choice O1): \"search\" still lists \"searchlight\"",
        "forbiddenNeverReturned":
            "word beginnings the spec rules out after Return (M9, O1) are listed below the whole words: \"searchlight\" for search, \"portal\" for port",
        "marksAreWhatMatched":
            "the row marks the typed letters, not the word that matched: \"search\" is marked inside \"searches\" and \"searchlight\", and quoted phrases are not marked",
        "newestIsNewestFirst": "there is no Newest choice: the list is whole words first, then word beginnings, each newest first",
        "oldestIsOldestFirst": "there is no Oldest choice: the list is the same as Newest's",
        "correctsWhenNothingIsFound": "no typing mistake is corrected: \"calender\", \"gazeebo\", \"camelion\" find nothing",
        "correctionsStayInBounds":
            "a compound typed short is matched as the beginning of a word: \"pool_drain_timeou\" finds \"pool_drain_timeout\" (M2, M9)",
        "mentionPillsMatchTheirPerson": "a pill is only the name it shows: \"jberg\", \"dkim2\", \"@weili\" and a full user ID find nothing",
        "mentionsFindEveryMention": "\"mentions:\" is searched as text, so a question with it finds nothing",
        "orListsEitherSide": "an uppercase OR is a word that must be in the message: \"albatross OR bluejay\" finds nothing",
        "repeatedModifiersCombine": "modifiers are text, so \"from:@praman from:@tortega\" and \"in:#engineering in:#design\" find nothing",
        "datesAreReadInTheViewersTimeZone": "dates are text, so a question with on:, before:, after: or during: finds nothing",
        "coverageNamesEveryIncompleteConversation":
            "in: is text, so a search scoped to one conversation reports every incomplete conversation of the account",
        "coverageCountsAreExact": "messages that will never be readable are counted as waiting for keys",
        "coverageDateIsTheOldestHeld": "the coverage says history is incomplete but not how far back it was searched",
        "termsBeyondBoundsMatchAsTyped": "an excluded word is searched as text: \"kayak -paddel\" finds nothing, not both kayak messages",
        "R4": "match quality below a whole word does not count: \"cafe\" before \"café\" for café, \"kiwi_rollout\" before \"kiwi rollout\"; \"deploy*\" finds nothing",
        "R5": "closeness does not count: the words far apart come before the words side by side when newer",
        "R7": "how much a conversation is used does not count",
        "R8": "who wrote it does not count",
        "R9": "equal messages fall to the newer document key, not to the event ID",
        "R10.1": "whole words come before word beginnings whatever their age: \"budget\" a year old before \"budgeting\" today",
        "R10.3": "\"release notes\" side by side a month old comes after the two words scattered today",
        "R10.4": "a conversation never opened comes before one used daily",
    ]

    /// Today's search against each hard rule.
    @Test(arguments: HardRule.allCases)
    func todaysSearchAgainstTheHardRule(_ rule: HardRule) async throws {
        // Arrange
        let run = try await SharedRuns.today.value()

        // Act
        let violations = run.violations(of: rule)

        // Assert
        Self.judge(rule.rawValue, violations.map(\.description))
    }

    /// Today's search against each must-rule of order.
    @Test(arguments: SharedRuns.orderStatements)
    func todaysSearchAgainstTheOrderRule(_ statement: String) async throws {
        // Arrange
        let run = try await SharedRuns.today.value()

        // Act
        let violations = run.orderViolations(of: statement)

        // Assert
        Self.judge(statement, violations.map(\.description))
    }

    /// Writes the baseline report to the file `FABRIC_SEARCH_YARDSTICK_REPORT` names (`docs/research/search-yardstick.md`
    /// takes its figures from it). Runs only when asked.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FABRIC_SEARCH_YARDSTICK_REPORT"] != nil))
    func writeTheBaselineReport() async throws {
        // Arrange
        let today = try await SharedRuns.today.value()
        let truth = try await SharedRuns.truth.value()
        let path = ProcessInfo.processInfo.environment["FABRIC_SEARCH_YARDSTICK_REPORT"] ?? ""

        // Act
        let weights = try await SharedRuns.startingWeights.value()
        let report =
            Self.ownerExamples(today)
            + YardstickReport.markdown(today, title: "Today's search (develop)", ceiling: truth)
            + "\n" + YardstickReport.markdown(weights, title: "The spec's starting weights (R10) over the yardstick's reading", ceiling: truth)
            + "\n" + (try await Self.worseEngineTable())

        // Assert
        try report.write(toFile: path, atomically: true, encoding: .utf8)
        #expect(!report.isEmpty)
    }

    /// Judges the first-page work of the larger corpora (`LargerCorpusTests`): `grown` lists the questions whose work
    /// grew past the bound.
    static func judgeWork(_ grown: [String]) {
        judge("firstPageWork", grown)
    }

    /// The owner's two reports in figures: where the answer to "search" ranks and what the first five results say, and
    /// the first five results for the short words "art", "act" and "age".
    private static func ownerExamples(_ run: YardstickRun) -> String {
        var lines = ["## The owner's examples", "", "| Query | Rank of the answer | The first five results |", "|---|---|---|"]
        for text in ["search", "art", "act", "age"] {
            guard let query = run.corpus.queries.first(where: { $0.text == text }) else { continue }
            let hits = run.answers(to: query).relevant
            let answer = query.grades.first { $0.value == .answer }?.key
            let rank = hits.firstIndex { $0.message == answer }.map { String($0 + 1) } ?? "not listed"
            let firstFive = hits.prefix(5).map { "\"\(run.corpus.message($0.message)?.text.replacing("\n", with: " ").replacing("|", with: "/") ?? "")\"" }
            lines.append("| `\(text)` | \(rank) of \(hits.count) | \(firstFive.joined(separator: "; ")) |")
        }
        return lines.joined(separator: "\n") + "\n\n"
    }

    /// What each deliberately worse engine does to the overall scores and the rules, on the planted messages alone.
    private static func worseEngineTable() async throws -> String {
        let corpus = try await SharedCorpus.planted.value()
        let truth = try await SharedRuns.plantedTruth.value()
        var lines = [
            "## The deliberately worse engines (planted messages alone)", "",
            "| Engine | Success at 1 | nDCG at 10 | Exact sets | Hard rules broken | Order statements broken |", "|---|---|---|---|---|---|",
        ]
        for (name, run) in [("the truth", truth)] + (try await worseRuns(corpus)) {
            let scores = run.scores()
            let rules = HardRule.allCases.filter { !run.violations(of: $0).isEmpty }.map(\.rawValue)
            let statements = SharedRuns.orderStatements.filter { !run.orderViolations(of: $0).isEmpty }
            lines.append(
                "| \(name) | \(Int((scores.successAtOne * 100).rounded()))% | \(Int((scores.ndcgAtTen * 100).rounded()))% | \(scores.exactSets.right) of \(scores.exactSets.of) | \(rules.joined(separator: ", ")) | \(statements.joined(separator: ", ")) |")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Every worse engine's run on `corpus`.
    private static func worseRuns(_ corpus: Corpus) async throws -> [(String, YardstickRun)] {
        var runs: [(String, YardstickRun)] = []
        for fault in WorseEngine.Fault.allCases {
            runs.append((fault.rawValue, try await YardstickRun.measure(WorseEngine(corpus: corpus, fault: fault), on: corpus)))
        }
        return runs
    }

    /// Fails on violations, or, for a known failure, expects them.
    private static func judge(_ name: String, _ violations: [String]) {
        if let reason = knownFailures[name] {
            withKnownIssue(Comment(rawValue: reason)) {
                #expect(violations.isEmpty, "\(violations.count) violations, first: \(violations.prefix(3))")
            }
        } else {
            #expect(violations.isEmpty, "\(violations.count) violations, first: \(violations.prefix(3))")
        }
    }
}
