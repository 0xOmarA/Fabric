import Foundation

enum RunnerProbe {
    /// The stand-in records the TMPDIR the runner gave it.
    static let standIn = """
        #!/bin/sh
        printf '%s\\n' "$TMPDIR" >> "$LOG"
        mkdir -p "${TMPDIR}/TemporaryDirectory.stand"
        """
}
