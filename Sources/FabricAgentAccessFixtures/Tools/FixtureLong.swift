internal import FabricAgentAccess
internal import FabricMCP

/// `fixture_long {steps, step_ms}` (agent access 7, 7.3): an in-call long operation. Its body reports progress 0 as it
/// starts, then holds `steps` steps of `step_ms` each on the process's clock (`QueryContext.clock`, the injected one in
/// a test host) and reports progress after each through the call's `ProgressReporter`, which sends `notifications/progress` only to a request that carried
/// a `progressToken`, strictly increasing and at most every 500 ms. A cancelled call (`notifications/cancelled`) cancels
/// the body's task, whose step ends at once, so the body stops within the step it was in and reports nothing more.
enum FixtureLong: QueryTool {
    /// How many steps and how long each lasts.
    struct Input: ToolInput {
        /// How many steps.
        let steps: Int64
        /// Each step's length in milliseconds.
        let stepMilliseconds: Int64

        /// The shape.
        static let shape = ObjectShape(
            Input.init(steps:stepMilliseconds:), Field("steps", \.steps, doc: "How many steps the operation holds.", rule: .range(1...20)),
            Field("step_ms", \.stepMilliseconds, doc: "How long each step lasts, in milliseconds.", rule: .range(0...900)))
    }

    /// The steps held.
    struct Output: ToolOutput, Hashable {
        /// How many steps were held.
        let steps: Int64

        /// The shape.
        static let shape = ObjectShape(Output.init(steps:), Field("steps", \.steps, doc: "How many steps were held."))
    }

    /// The wire name.
    static let name: ToolName = "fixture_long"
    /// The title.
    static let title: StaticString = "Fixture Long"
    /// What the model reads.
    static let description: ToolDescription = "Test fixture: holds a number of timed steps within the call, reporting progress after each."
    /// Read Only.
    static let scope = ScopeRule<Input>.read
    /// Reads nothing but its arguments.
    static let effect = ToolEffect.readsLocalState

    /// Holds each step, then reports it; stops at the step a cancel ended.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        var held: Int64 = 0
        await context.progress.report(progress: held, total: input.steps, message: "Holding the fixture's steps.")
        while held < input.steps {
            if input.stepMilliseconds > 0, await context.clock.sleep(for: .milliseconds(input.stepMilliseconds)) == .cancelled {
                return Output(steps: held)
            }
            held += 1
            await context.progress.report(progress: held, total: input.steps, message: "Holding the fixture's steps.")
        }
        return Output(steps: held)
    }
}
