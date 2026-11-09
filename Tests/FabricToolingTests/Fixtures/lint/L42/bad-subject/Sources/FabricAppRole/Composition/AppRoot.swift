/// The composition root the tests build as the role does.
package struct AppRoot {
    /// The root over its engine.
    package let engine: SendEngine

    /// The root builds the engine.
    package init() {
        engine = SendEngine.open()
    }
}
