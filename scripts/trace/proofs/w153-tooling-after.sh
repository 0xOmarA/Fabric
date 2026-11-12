#!/bin/bash
# The after sample of W15.3's tooling area (docs/TRACE.md section 15): each Sources target of the area sampled again
# with the first sample's seed and counts and each of its survivors' files named, its report saved as
# scripts/trace/mutation-sample/w153-<Target>.json (FabricTestServer's second seed as w153-FabricTestServer-2.json).
#
# Run from the repository root through the machine queue: scripts/trace/proofs/w153-tooling-after.sh .build/b [TARGET...]
set -u
scratch=$1
shift
sample=scripts/trace/mutation-sample
run() {
    local report=$1
    shift
    echo "== $report: scripts/mutate.sh $*"
    scripts/mutate.sh --scratch-path "$scratch" --files-per-target 1 --per-file 1 --report "$sample/$report" "$@"
    echo "== $report: exit $?"
}
TARGETS=("$@")
wanted() { [[ ${#TARGETS[@]} -eq 0 ]] || [[ " ${TARGETS[*]} " == *" $1 "* ]]; }
wanted FabricTestDriver && run w153-FabricTestDriver.json --target FabricTestDriver --seed 1 Sources/FabricTestDriver/Accessibility/AXNode.swift
wanted FabricTestDoubles && run w153-FabricTestDoubles.json --target FabricTestDoubles --seed 1 Sources/FabricTestDoubles/Base/Timeline/SyntheticTimeline.swift
wanted FabricTestHarness && run w153-FabricTestHarness.json --target FabricTestHarness --seed 1 Sources/FabricTestHarness/Design/GeometryAudit.swift
wanted FabricTestServer && run w153-FabricTestServer.json --target FabricTestServer --seed 1
wanted FabricTestServer && run w153-FabricTestServer-2.json --target FabricTestServer --seed 2 Sources/FabricTestServer/Routes/RoomVersions.swift
wanted FabricTestScratch && run w153-FabricTestScratch.json --target FabricTestScratch --seed 1
wanted FabricTestScratchTesting && run w153-FabricTestScratchTesting.json --target FabricTestScratchTesting --seed 1
wanted FabricTestTime && run w153-FabricTestTime.json --target FabricTestTime --seed 1
wanted FabricBench && run w153-FabricBench.json --target FabricBench --seed 1
git status --short -- Sources
