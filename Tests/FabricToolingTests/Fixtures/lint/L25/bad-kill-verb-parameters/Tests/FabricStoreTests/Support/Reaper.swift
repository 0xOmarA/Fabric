import Darwin
import FabricTestHarness

/// A test's own kill helper with a parameter: no verb exemption, so its body is a kill, and so is every call of it.
func kill(_ child: pid_t) {
    Darwin.kill(child, SIGKILL)
}

/// A host whose kill verb takes the signal: its callers are kills, whatever they pass.
struct Reaper {
    /// The process.
    let process: ManagedProcess

    /// Sends the signal it is given.
    func kill(signal: ProcessSignal) {
        process.send(signal)
    }
}
