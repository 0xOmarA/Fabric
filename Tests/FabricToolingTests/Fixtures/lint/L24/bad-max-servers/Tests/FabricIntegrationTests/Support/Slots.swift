import Foundation

/// The slot cap a fixture reads.
enum Slots {
    /// The cap.
    static let cap = ProcessInfo.processInfo.environment["FABRIC_MAX_SERVERS"] ?? "8"
}
