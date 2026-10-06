/// Random bytes for the runtime's identities (`agent_file.file_id`), drawn from the system's cryptographically
/// secure generator.
enum RuntimeRandom {
    /// Sixteen random bytes.
    static func sixteenBytes() -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<16).map { _ in UInt8.random(in: 0...UInt8.max, using: &generator) }
    }
}
