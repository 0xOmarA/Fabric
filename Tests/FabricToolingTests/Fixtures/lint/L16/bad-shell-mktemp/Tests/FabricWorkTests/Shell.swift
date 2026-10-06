import Foundation

enum Shell {
    static let arguments = ["-c", "work=$(mktemp -d) && swift build --scratch-path \"$work\""]
}
