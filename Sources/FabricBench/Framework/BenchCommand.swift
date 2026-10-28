package import Foundation

/// A parsed `FabricBench` command line.
///
/// `scripts/bench.sh` is the only caller: it lists the scenarios, then runs each one several times and reports
/// on the reports. The two commands are the whole interface:
///
/// ```text
/// FabricBench list
/// FabricBench run <scenario> [--out <file>]
/// ```
package enum BenchCommand: Sendable, Equatable {
    /// Print every scenario name, one per line.
    case list
    /// Measure one scenario and write its `ScenarioReport` as JSON.
    case run(ScenarioName, destination: ReportDestination)

    /// Parses the arguments after the program name.
    package init(arguments: [String]) throws(BenchUsageError) {
        switch arguments.first {
        case "list" where arguments.count == 1:
            self = .list
        case "run" where arguments.count == 2:
            self = .run(try Self.scenarioName(arguments[1]), destination: .standardOutput)
        case "run" where arguments.count == 4 && arguments[2] == "--out":
            self = .run(try Self.scenarioName(arguments[1]), destination: .file(URL(filePath: arguments[3])))
        default:
            throw .unrecognised(arguments)
        }
    }

    /// A scenario name from the command line.
    private static func scenarioName(_ text: String) throws(BenchUsageError) -> ScenarioName {
        do {
            return try ScenarioName(text)
        } catch {
            throw .invalidScenarioName(error)
        }
    }
}

/// Where a run's report goes.
package enum ReportDestination: Sendable, Equatable {
    /// Standard output.
    case standardOutput
    /// A file, replaced if it exists.
    case file(URL)
}

/// Why the command line was refused.
package enum BenchUsageError: Error, Sendable, Equatable {
    /// The arguments match neither command.
    case unrecognised([String])
    /// The scenario name is malformed.
    case invalidScenarioName(ScenarioNameError)
}
