package import FabricMCP
package import FabricRuntime
package import FabricWork

/// A tool's arguments; their schema is derived from `shape` (agent access 5.1).
package protocol ToolInput: SchemaObject {}

/// A tool's structured result; its schema is derived from `shape`.
package protocol ToolOutput: SchemaObject {}

/// What every tool declares (agent access 5.3). A conforming type is the tool's whole definition: every requirement
/// but the body is a value, so the catalog describes a tool without running it and the generic tests read the
/// description. Test data (example arguments, effect probes) lives in the tool's scenario file, never here.
package protocol AccessTool: Sendable {
    /// The arguments.
    associatedtype Input: ToolInput
    /// The structured result.
    associatedtype Output: ToolOutput
    /// Failures of the tool's own domain beyond `ToolError`'s.
    associatedtype Failure: ToolDomainFailure = NoDomainFailures
    /// The wire name, `^[a-z][a-z0-9_]{2,47}$`, unique in the catalog.
    static var name: ToolName { get }
    /// The short human title (`title` and `annotations.title`).
    static var title: StaticString { get }
    /// What the model reads, at most 1,200 characters.
    static var description: ToolDescription { get }
    /// The base scope and the arguments that raise it (5.5).
    static var scope: ScopeRule<Input> { get }
    /// What kind of thing it does, as the user is told it (4.2).
    static var actionClass: ActionClass { get }
    /// Other classes its plans may prepare; empty by default.
    static var alsoActsIn: Set<ActionClass> { get }
    /// What the tool changes (5.7).
    static var effect: ToolEffect { get }
    /// What other people can see of what its commands do; the description ends with one sentence per effect, and a
    /// prepared command with an effect not listed here is refused (`OthersSee`). Empty by default.
    static var othersSee: Set<VisibleEffect> { get }
    /// The kinds of action the user is asked about first, per the grant's choices (4.2); empty by default. The
    /// description then says the operation waits for approval.
    static var asksAbout: Set<AskKind> { get }
    /// The owner-decision-15 facts that must hold (5.6).
    static var gate: ToolGate<Input> { get }
    /// The rate bucket; defaults to the effect's class (12.1).
    static var rate: AccessRateClass { get }
    /// The longest the body may run; 20 seconds by default.
    static var deadline: ToolDeadline { get }
    /// The latency class: the work AA-B5's count holds the tool to and the target of its reported figure; defaults
    /// from the effect (14).
    static var latency: LatencyClass { get }
}

extension AccessTool {
    /// Reads by default.
    package static var actionClass: ActionClass { .read }
    /// No other class.
    package static var alsoActsIn: Set<ActionClass> { [] }
    /// Nothing anyone else sees.
    package static var othersSee: Set<VisibleEffect> { [] }
    /// Nothing asked.
    package static var asksAbout: Set<AskKind> { [] }
    /// The effect's rate class.
    package static var rate: AccessRateClass { effect.defaultRate }
    /// Twenty seconds.
    package static var deadline: ToolDeadline { .standard }
    /// The effect's latency class.
    package static var latency: LatencyClass { effect.defaultLatency }
    /// Offered everywhere.
    package static var gate: ToolGate<Input> { .always }
}

/// A tool that reads (agent access 5.3): typed input to typed output through a context with no command submitter, so
/// a wrong declaration cannot make a reader write (5.4).
package protocol QueryTool: AccessTool {
    /// The body.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output
}
