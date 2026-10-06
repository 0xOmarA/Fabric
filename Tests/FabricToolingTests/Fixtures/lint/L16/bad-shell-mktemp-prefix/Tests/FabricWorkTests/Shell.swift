import Foundation

enum Shell {
    static let script = """
        #!/bin/sh
        work="$(mktemp -d -t fabric-work)"
        swift build --scratch-path "$work"
        """
}
