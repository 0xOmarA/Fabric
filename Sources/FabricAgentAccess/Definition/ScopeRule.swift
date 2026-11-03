package import FabricRuntime
package import FabricWork

/// A tool's scope (agent access 5.5): a base scope, raised by Boolean arguments that make a reader act. A value the
/// catalog reads without running anything; the dispatcher checks the base before decoding and each raising rule
/// after it.
package struct ScopeRule<Input: ToolInput>: Sendable {
    /// The scope every call needs.
    package let base: AccessScope
    /// The arguments that raise it, in declaration order.
    package let raises: [ScopeRaise<Input>]

    /// Needs `.read`.
    package static var read: ScopeRule {
        ScopeRule(base: .read, raises: [])
    }

    /// Needs `.readAndSend`.
    package static var readAndSend: ScopeRule {
        ScopeRule(base: .readAndSend, raises: [])
    }

    /// Needs `scope` too when `argument` is true (`read_messages`' `mark_as_read`), may then have `effect`, and acts in
    /// `actionClass`, the only class `QueryContext.raised` will submit.
    package func raising(
        to scope: AccessScope, when argument: any KeyPath<Input, Bool> & Sendable, effect: CommandEffect, class actionClass: ActionClass
    ) -> ScopeRule {
        ScopeRule(base: base, raises: raises + [ScopeRaise(scope: scope, argument: argument, effect: effect, actionClass: actionClass)])
    }
}

/// One raising rule of a `ScopeRule`.
package struct ScopeRaise<Input: ToolInput>: Sendable {
    /// The scope the call then needs.
    package let scope: AccessScope
    /// The argument that raises it.
    package let argument: any KeyPath<Input, Bool> & Sendable
    /// What the call may then change.
    package let effect: CommandEffect
    /// The class the raised submission acts in.
    package let actionClass: ActionClass

    /// Whether `input` raises the scope.
    package func applies(to input: Input) -> Bool {
        input[keyPath: argument]
    }
}
