/// Builds the work of a test.
struct WorkFixture {
    /// Makes the work on the clock the test passes, or on the real one when it passes none.
    static func make(time: TimeSource = .system) -> Work {
        Work(time: time)
    }
}
