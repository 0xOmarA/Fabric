/// Tracks a press so activation happens only on a release over the same logical target.
package struct ClickRelease {
    /// Whether a press started on the target.
    package private(set) var pressed = false

    /// Begins with no press.
    package init() {}

    /// Records the eligibility and location of the press.
    package mutating func press(inside: Bool) {
        pressed = inside
    }

    /// Consumes the press and returns whether the release completes the click.
    package mutating func release(inside: Bool) -> Bool {
        defer { pressed = false }
        return pressed && inside
    }
}
