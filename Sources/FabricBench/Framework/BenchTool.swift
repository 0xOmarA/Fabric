package import FabricTestDoubles
package import Foundation

/// Executes a `BenchCommand` and reports the process exit status.
///
/// Exit statuses follow `sysexits.h`, which `scripts/bench.sh` reads: 0 when the command worked, 64 for a
/// command line it could not parse, 70 when a scenario or the catalog failed. Reports go to the destination
/// the command names; every message for a person goes to standard error, so standard output stays clean
/// enough to be a report.
///
/// ```swift
/// let status = await BenchTool.run(arguments: ["list"])
/// ```
package enum BenchTool {
    /// Parses and executes `arguments`, the command line after the program name.
    package static func run(arguments: [String]) async -> ExitStatus {
        let command: BenchCommand
        do {
            command = try BenchCommand(arguments: arguments)
        } catch {
            write("usage: FabricBench list | run <scenario> [--out <file>] (\(error))\n", to: .standardError)
            return .usage
        }
        return await execute(command)
    }

    /// Executes a parsed command.
    package static func execute(_ command: BenchCommand) async -> ExitStatus {
        switch command {
        case .list:
            return list()
        case .run(let name, let destination):
            return await run(name, writingTo: destination)
        }
    }

    /// Prints the scenario names.
    private static func list() -> ExitStatus {
        do {
            let names = try BenchCatalog.scenarios().map(\.name.rawValue)
            write(names.map { $0 + "\n" }.joined(), to: .standardOutput)
            return .success
        } catch {
            write("FabricBench: the catalog is broken: \(error)\n", to: .standardError)
            return .failure
        }
    }

    /// Measures one scenario and delivers its report.
    private static func run(_ name: ScenarioName, writingTo destination: ReportDestination) async -> ExitStatus {
        do {
            let report = try await BenchRunner().measure(try BenchCatalog.scenario(named: name))
            try deliver(try report.jsonData(), to: destination)
            return .success
        } catch {
            write("FabricBench: \(name) failed: \(error)\n", to: .standardError)
            return .failure
        }
    }

    /// Writes report bytes to their destination.
    private static func deliver(_ data: Data, to destination: ReportDestination) throws(BenchOutputError) {
        switch destination {
        case .standardOutput:
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
        case .file(let url):
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                throw .writeFailed(url, SystemFailure(error))
            }
        }
    }

    /// Writes text to a standard stream.
    private static func write(_ text: String, to stream: StandardStream) {
        let handle =
            switch stream {
            case .standardOutput: FileHandle.standardOutput
            case .standardError: FileHandle.standardError
            }
        handle.write(Data(text.utf8))
    }
}

/// The process exit status, from `sysexits.h`.
package enum ExitStatus: Int32, Sendable, Equatable {
    /// The command worked.
    case success = 0
    /// The command line was malformed (`EX_USAGE`).
    case usage = 64
    /// A scenario or the catalog failed (`EX_SOFTWARE`).
    case failure = 70
}

/// A standard stream of the process.
private enum StandardStream {
    /// Standard output.
    case standardOutput
    /// Standard error.
    case standardError
}

/// Why a report could not be delivered.
package enum BenchOutputError: Error, Sendable, Equatable {
    /// The report file could not be written.
    case writeFailed(URL, SystemFailure)
}
