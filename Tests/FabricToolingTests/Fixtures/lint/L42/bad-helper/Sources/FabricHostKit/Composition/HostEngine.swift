/// The host kit's composition: it builds the engine itself.
package struct HostEngine {
    /// The engine.
    package let engine: SendEngine

    /// The host's engine.
    package init() {
        engine = SendEngine()
    }
}
