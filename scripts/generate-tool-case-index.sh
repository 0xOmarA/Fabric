#!/usr/bin/env bash
# Writes the generic tests' generated files from the scenario files and the body files (agent access 17.4, 17.5):
#
# - Tests/FabricSystemTests/AgentAccess/Support/Generated/ToolCaseIndex.swift: every `extension <Name>ToolTests:
#   ToolCaseProvider` or `struct <Name>ToolTests: ToolCaseProvider` in Tools/*ToolTests.swift and
#   Framework/*ToolTests.swift (the production tools' and the fixtures' scenario files), and every type declared
#   `: LeakProbeProvider` in those files, each list sorted by type name. Swift cannot enumerate a protocol's conformers
#   and Fabric takes no macros, so the generic tests join the catalog's descriptors with this index: adding a scenario
#   file adds its cases with no other edit.
# - Tests/FabricSystemTests/AgentAccess/Generic/Generated/<Body>/<Provider><Body>Tests.swift: for every body file
#   Generic/<Body>.swift (a file of Generic/ not named *Tests.swift) and every provider of the index, one
#   `@Suite(.scratchDirectory, .genericCaseSlot)` holding one `@Test(arguments: <Provider>.toolCases, [MCPClientEra.modern, .legacy])`
#   per body function (a `static func <name>(toolCase: ToolCase, era: MCPClientEra` of the body file), which calls
#   `<Body>.<name>(toolCase:era:)`. Swift Testing 6.4's `--filter` matches test IDs without their arguments, so a
#   provider's cases can be selected alone only as functions
#   of their own. The file names `<Provider>.toolCases` symbolically, so it does not change when a provider gains a
#   case, and there is one file per body and provider (never one per provider), so a later body file adds files and
#   re-admits no old case. Each body call leases a started world (`GenericWorlds`, Support/GenericWorlds.swift) that
#   never ran its case and uses it alone while the case holds one of the generic cases' slots (`.genericCaseSlot`,
#   Support/GenericCaseSlots.swift), so the suites run side by side without `.serialized`. The families a generic body
#   file exists for are exactly the body files of Generic/: removing one removes its generated suites.
#
# Nobody edits the generated files by hand; `scripts/test.sh` runs this script before building the system tests, and
# lint L38 (AA-L8) fails on each generated file that differs from what it writes, that is missing, or that no body and
# provider asks for any more.
#
# Usage: scripts/generate-tool-case-index.sh [--source DIR] [--check]
#
#   --source DIR   the agent-access system tests' folder (default: Tests/FabricSystemTests/AgentAccess of this
#                  repository); the generated files are written under it, so a test can regenerate a scratch copy
#   --check        write nothing; exit 1 when a generated file differs from what the script writes, is missing or is
#                  stale, printing each such file's path relative to DIR on standard output and a line naming it on
#                  standard error
#
# The work is done in one process by scripts/lib/tool-case-index.py (the shell version started several processes per
# generated suite: 109 s on a loaded Mac, 2026-11-17, before every compile-only check and test run).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
exec /usr/bin/python3 -I "$SCRIPT_DIR/lib/tool-case-index.py" "$REPO_ROOT" "$@"
