/// Installs the test VFS in a test process.
enum Connection {
    /// Opens.
    static func open() {
        #if DEBUG
            SQLiteTestVFS.installInTestProcess()
        #endif
    }
}
