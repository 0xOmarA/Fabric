/// A hook whose first pass a test holds at a `HeldGate`, as a busy Mac or a slow store would hold an earlier read, while
/// every later pass goes through: the test lets a later read land first, then releases the first and waits for it to
/// land (`firstLanded`).
///
/// ```swift
/// let held = HeldFirstPass()
/// open.session.health.deliveryRead = { await held.pass() }
/// open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
/// ```
@MainActor
final class HeldFirstPass {
    /// The gate the first pass waits at.
    let gate = HeldGate()
    /// How many passes started.
    private(set) var passes = 0
    /// Whether the first pass went through the gate.
    private(set) var firstLanded = false

    /// A gate that holds the first pass.
    init() {}

    /// The first pass waits until `gate` is released; every later one goes through at once.
    func pass() async {
        passes += 1
        guard passes == 1 else {
            return
        }
        await gate.pass()
        firstLanded = true
    }
}
