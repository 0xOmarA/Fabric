internal import Foundation

/// A run written as Markdown: the scores class by class, the hard rules and the order rules with examples, the three
/// worst classes by example, and the first page's counted work. What `docs/research/search-yardstick.md` records.
package enum YardstickReport {
    /// The report of `run`, with `ceiling` (the truth's run) beside the scores when given.
    package static func markdown(_ run: YardstickRun, title: String, ceiling: YardstickRun? = nil) -> String {
        var lines = ["## \(title)", "", "Corpus: \(run.corpus.messages.count) messages, seed \(run.corpus.seed), \(run.corpus.queries.count) questions.", ""]
        lines += [
            "### In plain words", "", "What kind of search, the share of questions whose first result is the answer, and nDCG at 10 (1.00 is the truth).", "",
            "| Kind of search | Questions | First result is the answer | nDCG at 10 | Exact sets |", "|---|---|---|---|---|",
        ]
        let byFamily = Dictionary(grouping: run.corpus.queries.filter(\.queryClass.isGraded), by: \.queryClass.family)
        for family in QueryFamily.allCases {
            guard let questions = byFamily[family] else { continue }
            let scores = Scores(questions, in: run)
            let exact = scores.exactSets.of == 0 ? "" : "\(scores.exactSets.right) of \(scores.exactSets.of)"
            lines.append("| \(family.rawValue) | \(scores.questions) | \(percent(scores.successAtOne)) | \(format(scores.ndcgAtTen)) | \(exact) |")
        }
        let lost = run.lostToOneMissingWord()
        lines += [
            "", "Lost only because one word of the query is missing from the right message (R3): \(lost.count) of \(run.scores().questions) graded questions"
                + (lost.isEmpty ? "." : ": " + lost.prefix(8).map { "`\($0.text)`" }.joined(separator: ", ") + (lost.count > 8 ? ", ..." : "") + "."),
        ]
        lines += ["", "### By class", ""]
        lines += ["| Class | Questions | Success at 1 | Precision at 5 | nDCG at 10 | MRR | Exact sets |", "|---|---|---|---|---|---|---|"]
        let byClass = run.scoresByClass()
        for (queryClass, scores) in byClass {
            lines.append(row(queryClass.rawValue, scores))
        }
        lines.append(row("**all**", run.scores()))
        if let ceiling {
            lines.append(row("*the truth (ceiling)*", ceiling.scores()))
        }
        lines += ["", "### Hard rules", "", "| Rule | Violations | First example |", "|---|---|---|"]
        for rule in HardRule.allCases {
            let violations = run.violations(of: rule)
            lines.append("| \(rule) | \(violations.count) | \(violations.first.map { escape($0.description) } ?? "") |")
        }
        lines += ["", "### Order rules (pairs)", "", "| Statement | Pairs broken | First example |", "|---|---|---|"]
        for statement in run.orderStatements {
            let violations = run.orderViolations(of: statement)
            let pairs = run.corpus.queries.flatMap(\.orderedPairs).filter { $0.statement == statement }.count
            lines.append("| \(statement) | \(violations.count) of \(pairs) | \(violations.first.map { escape($0.description) } ?? "") |")
        }
        lines += ["", "### The three worst classes, by example", ""]
        for (queryClass, scores) in byClass.sorted(by: { $0.1.ndcgAtTen < $1.1.ndcgAtTen }).prefix(3) {
            lines.append("**\(queryClass.rawValue)** (nDCG at 10 \(format(scores.ndcgAtTen))):")
            lines.append("")
            for query in run.corpus.queries.filter({ $0.queryClass == queryClass }).prefix(2) {
                let first = run.answers(to: query).relevant.first.map { quote($0.message, in: run) } ?? "nothing"
                let answer = query.grades.first { $0.value == .answer }.map { quote($0.key, in: run) } ?? "none"
                lines.append("- `\(query.text)`: first came \(first); the answer is \(answer).")
            }
            lines.append("")
        }
        lines += ["### First page work", "", "| Class | Mean examined | Most examined | Mean steps |", "|---|---|---|---|"]
        let classes = Dictionary(grouping: run.corpus.queries, by: \.queryClass)
        for queryClass in classes.keys.sorted() {
            let works = (classes[queryClass] ?? []).map { run.answers(to: $0).firstPageWork }
            let examined = works.map(\.examined)
            let steps = works.map(\.steps)
            lines.append(
                "| \(queryClass.rawValue) | \(examined.reduce(0, +) / max(1, examined.count)) | \(examined.max() ?? 0) | \(steps.reduce(0, +) / Int64(max(1, steps.count))) |")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// One table row of scores.
    private static func row(_ name: String, _ scores: Scores) -> String {
        let exact = scores.exactSets.of == 0 ? "" : "\(scores.exactSets.right) of \(scores.exactSets.of)"
        return "| \(name) | \(scores.questions) | \(format(scores.successAtOne)) | \(format(scores.precisionAtFive)) | \(format(scores.ndcgAtTen)) | \(format(scores.reciprocalRank)) | \(exact) |"
    }

    /// A whole percentage.
    private static func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }

    /// Two decimals.
    private static func format(_ value: Double) -> String {
        let hundredths = Int((value * 100).rounded())
        let fraction = hundredths % 100
        return "\(hundredths / 100).\(fraction < 10 ? "0" : "")\(fraction)"
    }

    /// `id` and its text, quoted.
    private static func quote(_ id: MessageID, in run: YardstickRun) -> String {
        "\(id) \"\(escape(run.corpus.message(id)?.text ?? ""))\""
    }

    /// `text` safe inside a table cell.
    private static func escape(_ text: String) -> String {
        text.replacing("|", with: "\\|").replacing("\n", with: " ")
    }
}
