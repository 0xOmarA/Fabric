import FabricTestDoubles

/// The test host and its library are not production.
enum HostCrash {
    /// A pause.
    static func pause(_ pause: CrashPause) {}
}
