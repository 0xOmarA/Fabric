import Foundation

enum Environment {
    static let folder = ProcessInfo.processInfo.environment["TMPDIR", default: "build"]
}
