import Foundation

enum Environment {
    static let folder = getenv("TMPDIR")
}
