import WebRTC

/// Production code makes the factory; L41 judges only test code.
@MainActor
enum Engine {
    /// The factory.
    static func factory() -> RTCPeerConnectionFactory { RTCPeerConnectionFactory() }
}
