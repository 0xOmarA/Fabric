import Foundation

enum Environment {
    static let folder = ProcessInfo.processInfo.environment["TMPDIR"] ?? "build"
}
