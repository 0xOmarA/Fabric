import Darwin

/// A child of the store tests.
struct Child {
    /// The child's pid.
    let pid: pid_t

    /// The verb itself: its body sends SIGKILL, its callers are the findings.
    func kill() {
        Darwin.kill(pid, SIGKILL)
    }
}
