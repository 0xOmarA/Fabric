"""A counterpart: tempfile follows the TMPDIR the harness sets to the peer's run folder."""

import tempfile

# Never "/tmp/x": a comment line is no path.
def scratch():
    return tempfile.TemporaryDirectory(prefix="peer-")
