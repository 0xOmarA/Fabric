import FabricCallMedia

/// Points an engine at the Mac's devices.
@MainActor
enum GateTests {
    /// The gate refuses it.
    static func refuses() -> WebRTCCallEngine { WebRTCCallEngine(configuration: .app, time: .system) }
}
