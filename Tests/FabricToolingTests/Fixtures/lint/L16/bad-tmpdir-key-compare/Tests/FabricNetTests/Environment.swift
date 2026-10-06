import Foundation

enum Environment {
    static let folder = ProcessInfo.processInfo.environment.first { $0.key == "TMPDIR" }?.value
}
