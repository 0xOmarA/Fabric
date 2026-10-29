/// Retries a failed attempt after a pause.
package struct Retry {
    /// Builds the engine.
    package func engine() -> Engine {
        Engine(time: .system)
    }
}
