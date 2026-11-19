import FabricTestSearchQuality
import Foundation

/// The one command's output for any engine's run: the numbers by kind of search and every hard rule that fails, printed
/// into the run's log (lines starting `YARDSTICK`), and the whole report written to the file
/// `FABRIC_SEARCH_YARDSTICK_REPORT` names when it is set.
///
/// ```swift
/// let run = try await YardstickRun.measure(engine, on: corpus)
/// try YardstickReportFile.write(run, title: "The search file through the seam")
/// ```
///
/// The command: `FABRIC_SEARCH_YARDSTICK_REPORT=<file> scripts/test-target.sh FabricSearchQualityTests --scratch-path
/// .build/b -- --filter <the suite that measures the engine>`, through the limiter.
enum YardstickReportFile {
    /// Prints `run`'s summary and writes its report when asked.
    static func write(_ run: YardstickRun, title: String) throws {
        for line in summary(run, title: title) {
            print(line)
        }
        if let path = ProcessInfo.processInfo.environment["FABRIC_SEARCH_YARDSTICK_REPORT"] {
            try YardstickReport.markdown(run, title: title).write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    /// The summary's lines: the whole, each kind of search, each hard rule and order statement that fails.
    static func summary(_ run: YardstickRun, title: String) -> [String] {
        let scores = run.scores()
        var lines = [
            "YARDSTICK \(title): \(scores.questions) graded questions, first result right \(Int((scores.successAtOne * 100).rounded()))%, nDCG at 10 \(scores.ndcgAtTen)"
        ]
        let byFamily = Dictionary(grouping: run.corpus.queries.filter(\.queryClass.isGraded), by: \.queryClass.family)
        for family in QueryFamily.allCases {
            guard let questions = byFamily[family] else { continue }
            let kind = Scores(questions, in: run)
            let exact = kind.exactSets.of == 0 ? "" : ", exact sets \(kind.exactSets.right) of \(kind.exactSets.of)"
            lines.append("YARDSTICK kind \(family.rawValue): \(kind.questions) questions, first right \(Int((kind.successAtOne * 100).rounded()))%, nDCG \(kind.ndcgAtTen)\(exact)")
        }
        for rule in HardRule.allCases {
            let violations = run.violations(of: rule)
            if !violations.isEmpty {
                lines.append("YARDSTICK rule \(rule) fails: \(violations.count), e.g. \(violations[0])")
            }
        }
        for statement in run.orderStatements {
            let violations = run.orderViolations(of: statement)
            if !violations.isEmpty {
                lines.append("YARDSTICK order \(statement) fails: \(violations.count), e.g. \(violations[0])")
            }
        }
        return lines
    }
}
