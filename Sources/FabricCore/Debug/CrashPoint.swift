#if DEBUG
    internal import FabricCrashFile
#endif
package import Foundation
internal import os
internal import Synchronization

/// A named place where a debug build can be made to die or fail on purpose (backbone 11, DC 20.3).
///
/// Crash tests kill a process at every point of a pipeline (`sync.afterSegment(k)`, `intent.afterLocalCommit`)
/// and check that the next owner converges without loss or duplicates (BB-A4, PN-S4). Code calls
/// `reach()` at the point; nothing happens unless a rule armed it, through `CrashPoints.arm` in process or
/// the `FABRIC_CRASH_POINTS` environment value of a spawned host, or for the calling task only through
/// `CrashPoints.withRules` (a `CrashScope`). Release builds never act on rules, and hold no code that could: the
/// process-wide arming, its environment reader and the variable's name exist in debug builds only, so a release
/// binary (the owner's app) contains neither the string `FABRIC_CRASH_POINTS` nor a function that reads it.
///
/// A store boundary (`store.beforeCommit`, `shared.<kind>.afterCommit`, `lease.afterBump`) carries the file it
/// writes, so an out-of-scope reach can be charged to the crash world whose root holds that file.
///
/// ```swift
/// if CrashPoint("sync.afterSegment", index: k).reach() == .fail { throw .injected }
/// ```
package struct CrashPoint: Sendable, Hashable {
    /// The dotted name, such as `sync.afterSegment`.
    package let name: String
    /// The occurrence index for points that repeat within one operation.
    package let index: CrashPointIndex
    /// The file the point writes, for store boundaries.
    package let file: CrashPointFile

    /// A point without an index.
    package init(_ name: String) {
        self.name = name
        index = .none
        file = .unbound
    }

    /// A repeating point at occurrence `index`.
    package init(_ name: String, index: Int) {
        self.name = name
        self.index = .at(index)
        file = .unbound
    }

    /// A store boundary that writes `file`; its occurrence is the world's ordinal (`CrashBoundary.occurrence`).
    package init(_ name: String, writing file: URL) {
        self.name = name
        index = .none
        self.file = .writes(file)
    }

    /// The point as written in rules: `name` or `name(k)`.
    package var text: String {
        switch index {
        case .none: name
        case .at(let value): "\(name)(\(value))"
        }
    }

    /// Reaches the point. In a task inside `CrashPoints.withRules`, the task's `CrashScope` alone decides
    /// (`fail`, `halt` or `pause`), so a test's rules never reach another test's tasks. Elsewhere the process-wide
    /// arming decides: an armed `terminate` rule kills the process with `SIGKILL` (no cleanup runs, B6); an armed
    /// `fail` rule returns `.fail` for the caller to throw its own injected failure.
    ///
    /// A process whose `FABRIC_CRASH_POINTS` value did not parse exits with `EX_CONFIG` at the first point
    /// it reaches, whatever the point: a crash test with a typo in its rule then fails visibly (the driver
    /// sees an exit status where it expected `SIGKILL`) instead of passing without the crash happening.
    package func reach() -> CrashPointOutcome {
        #if DEBUG
            reach(in: .debug)
        #else
            reach(in: .release)
        #endif
    }

    /// Reaches the point as a build of `configuration` does: a release build always proceeds, without reading
    /// any arming, counting the point or recording a fault. Separate from `reach()` so a debug-built test can
    /// prove that the release path ignores every rule. In a release build the debug path is not compiled, so this
    /// is the proceed answer whatever it is asked.
    package func reach(in configuration: CrashPointBuild) -> CrashPointOutcome {
        #if DEBUG
            switch configuration {
            case .release:
                return .proceed
            case .debug:
                return debugReach()
            }
        #else
            return .proceed
        #endif
    }

    #if DEBUG
    /// The debug build's reach: the task's scope, or else the process-wide arming.
    private func debugReach() -> CrashPointOutcome {
        if let scope = CrashPoints.scope {
            return scope.reach(self)
        }
        if case .writes(let written) = file {
            CrashLiveWorlds.recordUnscoped(self, file: written)
        }
        switch CrashPoints.decision(for: self) {
        case .proceed:
            return .proceed
        case .fail:
            return .fail
        case .terminate:
            kill(getpid(), SIGKILL)
            _exit(EXIT_FAILURE)
        case .trap:
            CrashPoints.trap(at: text)
        case .refuseMalformedEnvironment(let error):
            Log.launch.fault(
                "exiting at crash point \(text, privacy: .public): \(CrashPoints.environmentVariable, privacy: .public) is malformed (\(error.entry, privacy: .public))"
            )
            _exit(EX_CONFIG)
        }
    }
    #endif
}

/// Which build's crash-point behaviour applies.
package enum CrashPointBuild: Sendable, Hashable {
    /// Debug builds act on rules.
    case debug
    /// Release builds never act on rules.
    case release
}

/// The file a crash point writes.
package enum CrashPointFile: Sendable, Hashable {
    /// A named point inside a component's work, not tied to one file.
    case unbound
    /// A store boundary writing this database file.
    case writes(URL)
}

/// Whether a crash point carries an occurrence index.
package enum CrashPointIndex: Sendable, Hashable {
    /// The point happens once per operation.
    case none
    /// The point's occurrence index.
    case at(Int)
}

/// What the caller of `reach()` does next.
package enum CrashPointOutcome: Sendable, Equatable {
    /// Continue normally.
    case proceed
    /// Throw the caller's injected failure.
    case fail
}

/// The process-wide crash-point configuration: the rules armed so far, starting with the environment's. The arming,
/// its environment reader and the variable's name are debug-build only (see `CrashPoint`).
package enum CrashPoints {
    #if DEBUG
    /// The environment value a spawned process reads its rules from, such as
    /// `sync.afterSegment(2)=terminate,sync.afterParse=fail` (the action defaults to `terminate`; a name
    /// without an index, or with `(*)`, matches every occurrence). Debug builds only.
    package static let environmentVariable = "FABRIC_CRASH_POINTS"

    /// The arming state, read from the environment on first use.
    private static let arming = Mutex<CrashPointArming>(environmentArming())
    #endif

    /// The calling task's crash world, inherited by child and unstructured tasks; `nil` outside every scope.
    @TaskLocal package static var scope: CrashScope?

    /// Runs `operation` with `rules` armed for its tasks only, in a new scope over the stores under `world`;
    /// `onHalt` runs at the instant a `halt` rule matches. `operation` receives the scope to read its boundaries
    /// and faults.
    package static func withRules<Value, Failure: Error>(
        _ rules: [CrashScopeRule], world: URL, onHalt: @escaping @Sendable (CrashBoundary) -> Void = { _ in },
        isolation: isolated (any Actor)? = #isolation,
        _ operation: (CrashScope) async throws(Failure) -> Value
    ) async throws(Failure) -> Value {
        let scope = CrashScope(world: world, rules: rules, onHalt: onHalt)
        return try await withScope(scope, isolation: isolation) { () async throws(Failure) -> Value in
            try await operation(scope)
        }
    }

    /// Runs `operation` inside `scope`: its tasks reach points through the scope, and the scope's world is live
    /// for the out-of-scope check until `operation` returns.
    package static func withScope<Value, Failure: Error>(
        _ scope: CrashScope, isolation: isolated (any Actor)? = #isolation,
        _ operation: () async throws(Failure) -> Value
    ) async throws(Failure) -> Value {
        CrashLiveWorlds.enter(scope)
        defer { CrashLiveWorlds.leave(scope) }
        let result: Result<Value, Failure> = await $scope.withValue(scope) { () async -> Result<Value, Failure> in
            do throws(Failure) {
                return .success(try await operation())
            } catch {
                return .failure(error)
            }
        }
        return try result.get()
    }

    /// `work` bound to the calling task's scope, for a hop the task-local value does not follow (a thread of
    /// its own, a dispatch queue): the work reaches its points in the same world as the caller.
    package static func bound<Value>(_ work: @escaping @Sendable () -> Value) -> @Sendable () -> Value {
        #if DEBUG
            let captured = scope
            return { $scope.withValue(captured) { work() } }
        #else
            return work
        #endif
    }

    #if DEBUG
    /// Arms a rule in this process; a process whose environment rules were malformed stays refused. Debug builds only.
    package static func arm(_ rule: CrashPointRule) {
        arming.withLock { $0 = $0.arming(rule) }
    }

    /// Removes every rule whose name is `name`.
    package static func disarm(name: String) {
        arming.withLock { $0 = $0.disarming(name: name) }
    }

    /// What reaching `point` does under the process-wide arming.
    static func decision(for point: CrashPoint) -> CrashPointDecision {
        arming.withLock { $0.decision(for: point) }
    }

    /// Stops the process at the point named `text` (a `trap` rule) with the trap instruction a Swift runtime trap
    /// executes (`fabric_crash_file_trap`), so it dies of `SIGTRAP` as of a real crash on whatever thread reached the
    /// point: the frame a crash report or a test copy's crash file names, kept out of line so it is always on the
    /// stack. Like `terminate`'s `SIGKILL`, a crash on purpose, never an error path. Debug builds only.
    @inline(never)
    static func trap(at text: String) -> Never {
        Log.launch.fault("crash point \(text, privacy: .public) traps the process on purpose")
        fabric_crash_file_trap()
        _exit(EXIT_FAILURE)
    }
    #endif

    /// Parses the environment format.
    package static func parse(_ text: String) throws(CrashPointRuleError) -> [CrashPointRule] {
        try text.split(separator: ",").map { entry throws(CrashPointRuleError) in
            try CrashPointRule(parsing: entry.trimmingCharacters(in: .whitespaces))
        }
    }

    #if DEBUG
    /// The arming of this process's environment, with a `fault` logged when the value does not parse, so
    /// the refusal is visible in the log as well as in the exit status.
    private static func environmentArming() -> CrashPointArming {
        let arming = CrashPointArming(environment: ProcessInfo.processInfo.environment[environmentVariable])
        if case .malformedEnvironment(let error) = arming {
            Log.launch.fault(
                "\(environmentVariable, privacy: .public) is malformed at \(error.entry, privacy: .public); crash points refuse to proceed"
            )
        }
        return arming
    }
    #endif
}

/// The crash-point configuration of one process.
///
/// A malformed `FABRIC_CRASH_POINTS` value is its own state rather than an empty rule list, so it fails
/// closed: every point refuses, and arming more rules in process cannot hide the typo.
package enum CrashPointArming: Sendable, Equatable {
    /// Rules in arming order; the last matching rule wins.
    case rules([CrashPointRule])
    /// The environment value did not parse.
    case malformedEnvironment(CrashPointRuleError)

    /// The arming described by an environment value; an absent value arms nothing.
    package init(environment text: String?) {
        do {
            self = .rules(try CrashPoints.parse(text ?? ""))
        } catch {
            self = .malformedEnvironment(error)
        }
    }

    /// This arming with `rule` added last.
    package func arming(_ rule: CrashPointRule) -> CrashPointArming {
        switch self {
        case .rules(let rules): .rules(rules + [rule])
        case .malformedEnvironment: self
        }
    }

    /// This arming without the rules named `name`.
    package func disarming(name: String) -> CrashPointArming {
        switch self {
        case .rules(let rules): .rules(rules.filter { $0.name != name })
        case .malformedEnvironment: self
        }
    }

    /// What reaching `point` does: the action of the last matching rule, or a refusal for every point when
    /// the environment was malformed.
    package func decision(for point: CrashPoint) -> CrashPointDecision {
        switch self {
        case .rules(let rules):
            switch rules.last(where: { $0.matches(point) })?.action {
            case .some(.terminate): .terminate
            case .some(.fail): .fail
            case .some(.trap): .trap
            case .none: .proceed
            }
        case .malformedEnvironment(let error):
            .refuseMalformedEnvironment(error)
        }
    }
}

/// What `reach()` does at one point.
package enum CrashPointDecision: Sendable, Equatable {
    /// No rule matches.
    case proceed
    /// A matching rule asks the caller to fail.
    case fail
    /// A matching rule kills the process with `SIGKILL`.
    case terminate
    /// A matching rule stops the process with the trap instruction, as a Swift runtime trap does.
    case trap
    /// The environment's rules were malformed: exit with `EX_CONFIG`.
    case refuseMalformedEnvironment(CrashPointRuleError)
}
