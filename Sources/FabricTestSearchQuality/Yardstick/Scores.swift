internal import Foundation

/// The graded measures of a run: success at 1, precision at 5, nDCG at 10 and mean reciprocal rank, per class and
/// overall, and for filter questions whether the returned set is exactly right.
package struct Scores: Sendable {
    /// Questions measured.
    package let questions: Int
    /// Share of questions whose first hit is the answer.
    package let successAtOne: Double
    /// Mean share of the first five hits that are the answer or about it.
    package let precisionAtFive: Double
    /// Mean nDCG of the first ten hits, gains 7, 3, 1 for answer, about, mentions (2^grade − 1).
    package let ndcgAtTen: Double
    /// Mean of 1 / the answer's rank within the first ten hits (0 when it is not there).
    package let reciprocalRank: Double
    /// Filter questions whose returned set is exactly the right set, and how many filter questions there were.
    package let exactSets: (right: Int, of: Int)

    /// The scores of `queries` in `run`.
    package init(_ queries: [GradedQuery], in run: YardstickRun) {
        let graded = queries.filter(\.queryClass.isGraded)
        let each = graded.map { Self.measures(of: $0, in: run) }
        let count = Double(max(1, graded.count))
        questions = graded.count
        successAtOne = each.map(\.success).reduce(0, +) / count
        precisionAtFive = each.map(\.precision).reduce(0, +) / count
        ndcgAtTen = each.map(\.ndcg).reduce(0, +) / count
        reciprocalRank = each.map(\.reciprocal).reduce(0, +) / count
        exactSets = (each.filter { $0.exact == true }.count, each.filter { $0.exact != nil }.count)
    }

    /// One question's measures; `exact` is nil for a question without modifiers.
    private static func measures(of query: GradedQuery, in run: YardstickRun)
        -> (success: Double, precision: Double, ndcg: Double, reciprocal: Double, exact: Bool?)
    {
        /// What the engine answered.
        let answers = run.answers(to: query)
        /// The gains of the first ten hits.
        let gains = answers.relevant.prefix(10).map { query.grades[$0.message]?.gain ?? 0 }
        /// Every hit, in order.
        let returned = answers.relevant.map(\.message)
        /// Whether the hits are exactly the relevant set.
        let exact = !answers.truncated && Set(returned) == query.relevant && returned.count == query.relevant.count
        return (
            gains.first == 3 ? 1 : 0, Double(gains.prefix(5).filter { $0 >= 2 }.count) / 5, ndcg(gains, ideal: query.grades.values.map(\.gain)),
            gains.firstIndex(of: 3).map { 1 / Double($0 + 1) } ?? 0, query.queryClass.isFiltered ? exact : nil
        )
    }

    /// nDCG at ten of `gains` (grades) against the best order of `ideal`.
    private static func ndcg(_ gains: [Int], ideal: [Int]) -> Double {
        let best = ideal.filter { $0 > 0 }.sorted(by: >).prefix(10)
        let idealValue = discounted(Array(best))
        return idealValue == 0 ? 0 : discounted(gains) / idealValue
    }

    /// The discounted cumulative gain of grades in rank order.
    private static func discounted(_ grades: [Int]) -> Double {
        grades.enumerated().reduce(0) { sum, entry in
            sum + (pow(2, Double(entry.element)) - 1) / log2(Double(entry.offset + 2))
        }
    }
}

extension YardstickRun {
    /// The graded questions the engine lost only because one word of the query is missing from the right message (the
    /// lead's and the spec author's measure of R3, "every word of the query must hold", 2026-11-17): the answer is not
    /// listed, and it holds every searched word as a whole word or another form of it but exactly one. Filter questions
    /// count by their searched word alone; `OR` and typing-mistake questions, whose answers lack a typed word by design,
    /// are left out. A rise here is the one figure that would reopen R3.
    package func lostToOneMissingWord() -> [GradedQuery] {
        let skipped: Set<QueryClass> = [.orQuery, .misspelling, .typoWithinBounds, .typoFoundRarely]
        return corpus.queries.filter { $0.queryClass.isGraded && !skipped.contains($0.queryClass) }.filter { query in
            guard let answer = query.grades.first(where: { $0.value == .answer })?.key,
                !answers(to: query).relevant.contains(where: { $0.message == answer })
            else { return false }
            let words = ReferenceText.words(of: corpus.message(answer)?.text ?? "")
            let terms = Array(Set(query.words.flatMap(ReferenceText.foldedWords)))
            let missing = terms.filter { ReferenceText.bestMatch(of: $0, in: words) != .whole }
            return terms.count > 1 && missing.count == 1
        }
    }

    /// The scores of every graded question.
    package func scores() -> Scores {
        Scores(corpus.queries, in: self)
    }

    /// The scores of each class with graded questions.
    package func scoresByClass() -> [(QueryClass, Scores)] {
        let byClass = Dictionary(grouping: corpus.queries.filter(\.queryClass.isGraded), by: \.queryClass)
        return byClass.keys.sorted().compactMap { queryClass in
            byClass[queryClass].map { (queryClass, Scores($0, in: self)) }
        }
    }
}
