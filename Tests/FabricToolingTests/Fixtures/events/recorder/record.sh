#!/usr/bin/env bash
# Records the event streams of Fixtures/events (README.md there) with the toolchain in use. Run it through the machine
# queue with a build folder inside the worktree's scratch path as the only argument: record.sh <build folder>.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
OUT="$(dirname "$HERE")"
BUILD="$1"
cd "$HERE" || exit 1
swift build --build-tests --scratch-path "$BUILD" || exit 1
# As scripts/test.sh runs swift test: the experimental fields carry each parameterized case's ID.
SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED=1 swift test --skip-build --scratch-path "$BUILD" \
    --event-stream-output-path "$OUT/recorded-parallel.jsonl" --xunit-output "$BUILD/recorded-parallel.xml"
echo "parallel run exit $? (1 expected: fails() and one case fail)"
swift test --skip-build --scratch-path "$BUILD" \
    --event-stream-output-path "$OUT/recorded-stable.jsonl" --xunit-output "$BUILD/recorded-stable.xml"
echo "stable-fields run exit $? (1 expected)"
SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED=1 swift test --skip-build --scratch-path "$BUILD" --filter NothingMatchesThis \
    --event-stream-output-path "$OUT/recorded-no-match.jsonl" --xunit-output "$BUILD/recorded-no-match.xml"
echo "no-match run exit $? (0 expected)"
RECORDER_CRASH=1 SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED=1 swift test --skip-build --scratch-path "$BUILD" \
    --event-stream-output-path "$BUILD/recorded-crash.jsonl" --xunit-output "$BUILD/recorded-crash.xml"
echo "crash run exit $? (non-zero expected)"
# The streams name the recorder's own folder; it is replaced by a fixed one so a fixture never holds a home folder.
/usr/bin/python3 -I -c '
import sys
here = sys.argv[1].replace("/", "\\/")
for path in sys.argv[2:]:
    with open(path) as stream:
        text = stream.read()
    with open(path, "w") as stream:
        stream.write(text.replace(here, "\\/fixture\\/recorder"))
' "$HERE" "$OUT"/recorded-*.jsonl
if [[ -e "$BUILD/recorded-crash.jsonl" ]]; then
    echo "SwiftPM wrote a stream for the crashed run: record it as a fixture and update README.md"
else
    echo "SwiftPM wrote no stream for the crashed run (as README.md says)"
fi
