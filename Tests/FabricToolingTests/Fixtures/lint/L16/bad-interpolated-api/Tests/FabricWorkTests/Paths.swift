import Foundation

enum Paths {
    static let nested = "\(FileManager.default.temporaryDirectory.path(percentEncoded: false))/fabric"
}
