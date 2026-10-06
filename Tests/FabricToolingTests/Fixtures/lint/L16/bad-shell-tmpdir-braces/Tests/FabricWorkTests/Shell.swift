import Foundation

enum Shell {
    static let arguments = ["-c", "mktemp -d \"${TMPDIR}/fabric.XXXXXX\""]
}
