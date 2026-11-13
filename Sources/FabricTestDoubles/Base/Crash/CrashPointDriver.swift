package import FabricCore
package import FabricTestScratch
package import Foundation

/// Starts a child process with crash-point rules armed and reports how it ended (backbone 11, DC 20.3).
///
/// A crash test arms `sync.afterSegment(2)` in a spawned host, lets it run, and checks that it died of
/// `SIGKILL` at that point rather than of anything else, then starts the next owner and checks that it
/// converges. The driver does the first half: it writes `FABRIC_CRASH_POINTS` from typed rules, runs the
/// child to its end, and classifies the end, so a crash test that expected a kill and saw a clean exit (the
/// point was never reached) or a configuration refusal (the rule had a typo) fails visibly.
///
/// ```swift
/// let launch = CrashLaunch(executable: hostURL, arguments: ["--root", root.path], rules: [.terminating("sync.afterParse")])
/// let result = try await CrashPointDriver.run(launch)
/// #expect(result.outcome == .killedAtCrashPoint)
/// ```
package enum CrashPointDriver {
    /// The `FABRIC_CRASH_POINTS` value that arms `rules`, in the format `CrashPoints.parse` reads.
    package static func environmentValue(for rules: [CrashPointRule]) -> String {
        rules.map(\.environmentText).joined(separator: ",")
    }

    /// Runs the child until it ends and classifies how.
    ///
    /// The child's output goes to a file in a scratch scope of its own (FabricTestScratch), deleted when the run
    /// ends however it ends.
    package static func run(_ launch: CrashLaunch) async throws(CrashDriverError) -> CrashRunResult {
        #if DEBUG
            do {
                return try await withScratchDirectory(named: "crash") { folder async throws(CrashDriverError) in
                    try await run(launch, outputIn: folder)
                }
            } catch {
                throw error.folded { .scratchUnavailable($0) }
            }
        #else
            throw .releaseBuild
        #endif
    }

    /// Runs the child with its standard output in a file of `folder`.
    private static func run(_ launch: CrashLaunch, outputIn folder: URL) async throws(CrashDriverError)
        -> CrashRunResult
    {
        let output = folder.appending(path: "fabric-crash-child.out")
        guard FileManager.default.createFile(atPath: output.path(percentEncoded: false), contents: nil) else {
            throw .outputUnavailable(output)
        }
        let ending = try await spawn(launch, standardOutput: output)
        do {
            let text = try String(contentsOf: output, encoding: .utf8)
            return CrashRunResult(outcome: CrashRunOutcome(ending), standardOutput: text)
        } catch {
            throw .outputUnreadable(output, SystemFailure(error))
        }
    }

    /// The environment that arms `rules` in a child: the crash-point variable in a debug build, nothing in a release
    /// build, where `run` refuses before any child starts.
    private static func armedEnvironment(_ rules: [CrashPointRule]) -> [String: String] {
        #if DEBUG
            [CrashPoints.environmentVariable: environmentValue(for: rules)]
        #else
            [:]
        #endif
    }

    /// Spawns the process with the rules in its environment and waits for it without blocking a thread.
    private static func spawn(_ launch: CrashLaunch, standardOutput: URL) async throws(CrashDriverError)
        -> ProcessEnding
    {
        let process = Process()
        process.executableURL = launch.executable
        process.arguments = launch.arguments
        process.environment = ProcessInfo.processInfo.environment
            .merging(launch.environment) { _, new in new }
            .merging(armedEnvironment(launch.rules)) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        do {
            process.standardOutput = try FileHandle(forWritingTo: standardOutput)
            process.standardError = FileHandle.nullDevice
            return try await ExternalWait.wait(on: "crash.child") { (resumer: TrackedResumer<ProcessEnding, any Error>) in
                process.terminationHandler = { finished in
                    resumer.resume(
                        returning: ProcessEnding(reason: finished.terminationReason, status: finished.terminationStatus)
                    )
                }
                do {
                    try process.run()
                } catch {
                    resumer.resume(throwing: error)
                }
            }
        } catch {
            throw .launchFailed(launch.executable, SystemFailure(error))
        }
    }
}

/// What to run and which rules to arm.
package struct CrashLaunch: Sendable {
    /// The program to start.
    package let executable: URL
    /// Its arguments.
    package let arguments: [String]
    /// The rules armed through `FABRIC_CRASH_POINTS`; none leaves the child unarmed.
    package let rules: [CrashPointRule]
    /// Extra environment values for the child, added to the parent's.
    package let environment: [String: String]

    /// A launch of `executable`.
    package init(
        executable: URL, arguments: [String] = [], rules: [CrashPointRule], environment: [String: String] = [:]
    ) {
        self.executable = executable
        self.arguments = arguments
        self.rules = rules
        self.environment = environment
    }
}

/// How the child ended and what it wrote.
package struct CrashRunResult: Sendable, Equatable {
    /// The classified end.
    package let outcome: CrashRunOutcome
    /// Everything the child wrote to standard output.
    package let standardOutput: String

    /// A result from its parts.
    package init(outcome: CrashRunOutcome, standardOutput: String) {
        self.outcome = outcome
        self.standardOutput = standardOutput
    }
}

/// The classified end of a crash-test child.
package enum CrashRunOutcome: Sendable, Equatable {
    /// The child exited with status zero: no armed point was reached.
    case completed
    /// The child died of `SIGKILL`, which is what an armed `terminate` rule does.
    case killedAtCrashPoint
    /// The child refused to continue because its rules did not parse (`EX_CONFIG`).
    case refusedMalformedRules
    /// The child exited with another status, such as the failure a `fail` rule injected.
    case exited(status: Int32)
    /// The child died of a signal other than `SIGKILL`: a crash the test did not ask for.
    case diedOfSignal(Int32)

    /// Classifies a process ending.
    fileprivate init(_ ending: ProcessEnding) {
        switch ending.reason {
        case .uncaughtSignal where ending.status == SIGKILL: self = .killedAtCrashPoint
        case .uncaughtSignal: self = .diedOfSignal(ending.status)
        case .exit where ending.status == 0: self = .completed
        case .exit where ending.status == EX_CONFIG: self = .refusedMalformedRules
        case .exit: self = .exited(status: ending.status)
        @unknown default: self = .exited(status: ending.status)
        }
    }
}

/// The raw end of a process, before classification.
private struct ProcessEnding: Sendable {
    /// Whether it exited or was killed by a signal.
    let reason: Process.TerminationReason
    /// The exit status, or the signal number.
    let status: Int32
}

/// The text a rule takes in `FABRIC_CRASH_POINTS`.
extension CrashPointRule {
    /// A rule that kills the process with `SIGKILL` at every occurrence of `name`.
    package static func terminating(_ name: String) -> CrashPointRule {
        CrashPointRule(name: name, index: .any, action: .terminate)
    }

    /// A rule that kills the process at occurrence `index` of `name`.
    package static func terminating(_ name: String, at index: Int) -> CrashPointRule {
        CrashPointRule(name: name, index: .exactly(index), action: .terminate)
    }

    /// A rule that makes `reach()` return `.fail` at every occurrence of `name`.
    package static func failing(_ name: String) -> CrashPointRule {
        CrashPointRule(name: name, index: .any, action: .fail)
    }

    /// The rule as `name[(k)]=action`, which `CrashPoints.parse` reads back to an equal rule.
    package var environmentText: String {
        let point =
            switch index {
            case .any: name
            case .exactly(let value): "\(name)(\(value))"
            }
        let verb =
            switch action {
            case .terminate: "terminate"
            case .fail: "fail"
            case .trap: "trap"
            }
        return "\(point)=\(verb)"
    }
}

/// Why the driver could not run the child.
package enum CrashDriverError: Error, Sendable, Equatable {
    /// The scratch folder for the child's output could not be created.
    case scratchUnavailable(ScratchFailure)
    /// The file the child's output goes to could not be created.
    case outputUnavailable(URL)
    /// The child ended but what it wrote could not be read back as UTF-8 text, so the output is lost rather
    /// than empty.
    case outputUnreadable(URL, SystemFailure)
    /// The child could not be started or waited for.
    case launchFailed(URL, SystemFailure)
    /// This is a release build, in which crash points never act, so no child is started.
    case releaseBuild
}
