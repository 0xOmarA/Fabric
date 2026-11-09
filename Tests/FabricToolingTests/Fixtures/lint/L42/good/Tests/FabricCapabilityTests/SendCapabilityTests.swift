// SendEngine() in a comment is no construction, and neither is "SendEngine.open()" in a string.

/// The test's own double, named like the production composer: the test's, not a subject.
final class Composer {
    /// A double.
    init() {}
}

/// Builds only the root, its own double and harness types, and calls methods on what the root built.
func sendsThroughTheRoot() {
    let root = AppRoot()
    let double = Composer()
    let recorder = Recorder()
    let label = "SendEngine()"
    _ = (root.engine, double, recorder, label, root.engine.self)
}
