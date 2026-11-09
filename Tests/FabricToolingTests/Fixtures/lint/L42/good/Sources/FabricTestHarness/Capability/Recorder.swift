/// A harness type: test support, never a subject.
package struct Recorder {
    /// A recorder.
    package init() {}
}

/// The harness builds its own types.
func record() -> Recorder {
    Recorder()
}
