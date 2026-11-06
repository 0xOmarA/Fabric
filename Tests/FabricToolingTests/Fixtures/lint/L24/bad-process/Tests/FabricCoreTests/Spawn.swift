import Foundation

/// Runs tools from a unit test.
enum Spawn {
    /// A Foundation process.
    static func plain() throws {
        let child = Process()
        try child.run()
    }

    /// The module-qualified spelling.
    static func qualified() throws {
        let child = Foundation.Process ( )
        try child.run()
    }

    /// The class method that starts at once.
    static func started(_ tool: URL) throws {
        _ = try Process.run(tool, arguments: [])
    }

    /// The C spawns.
    static func spawned(_ pid: UnsafeMutablePointer<pid_t>) {
        posix_spawn(pid, "/bin/true", nil, nil, [], nil)
        posix_spawnp(pid, "true", nil, nil, [], nil)
    }
}
