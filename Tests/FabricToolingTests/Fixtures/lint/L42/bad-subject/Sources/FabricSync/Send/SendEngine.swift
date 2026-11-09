/// The subject: what the composition builds and wires.
package struct SendEngine {
    /// An engine.
    package init() {}

    /// An engine opened over its store.
    package static func open() -> SendEngine {
        SendEngine()
    }
}

/// Another subject, whose name a test double also takes.
package final class Composer {
    /// A composer.
    package init() {}
}
