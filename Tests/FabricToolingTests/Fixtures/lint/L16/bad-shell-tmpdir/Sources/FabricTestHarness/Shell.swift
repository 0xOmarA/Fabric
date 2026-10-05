import Foundation

enum Shell {
    static let arguments = ["-c", "cd $TMPDIR && swift build"]
}
