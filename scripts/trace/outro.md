
## 13. Redesigned interface (DESIGN.md): added after W14.15

Reserved. The rows of the redesigned interface (DESIGN.md's design system, shared components and surfaces, 2.1 to
3.32, and the checks of section 5) are traced once W14.15 has landed the last Slack screens, so the table names the
tests those screens end with rather than the tests of a round that is still being rewritten. Until then L43 reads no
requirement from DESIGN.md, surface-map.md or apple-design-language.md, and this section holds no trace table.

DESIGN.md numbers its shared components C28 to C70 (revision 2's C1 to C27 are retired, and tests still cite some of
them), the same `C<n>` that PLAN 3 gives its failure modes. Their rows here will be `DS-C<n>` (`DS-C40` for the
message row), so no row of this section repeats or shadows a C row of section 3, and the source L43 gains for
DESIGN.md gives that prefix. This trace left these out of the C rows of section 3, and they are this section's first
candidates: @DESIGNCITED@.

## 14. Work lists

These counts are this trace's (W15.1), less what W15.3's records have closed since. W15.2 closes section 12; W15.3
closes every other Gap cell, either with a test that fails when the requirement breaks or by confirming the test the
trace found, each with the mutant it fails under.

@COUNTS@

## 15. Mutation sample (W15.3's input)

`scripts/mutate.sh` (PLAN W15.1) applies one mutant at a time to a Sources file, builds, runs the tests that own the
file and puts the file back byte for byte. Its operators: delete a call or statement, negate a condition, swap a
comparison, return early or a default, drop a write in a transaction, skip a cancellation check, reorder two awaits.
It samples a fixed number of mutants per file from a seed, so a run is repeatable. A mutant that does not compile is
not viable and counts apart; one that the owning tests pass is a survivor. `scripts/mutate.sh --help` gives the
options.

@SURVIVORS@

PN-BUD17's tests (section 5), checked by hand-made mutants rather than sampled (W15.1, after the second review, on the
tree of commit b545b6e3d): the three tests passed unmutated; with the `MallocSpaceEfficient` key and value deleted from
`Packaging/agent.plist.template`, `renderedAgentPlistStartsTheAgentInTheSpaceEfficientAllocatorMode` and
`hostsInTheAgentRoleStartInTheAgentsAllocatorMode` failed; with `EnvironmentVariables` dropped from the keys that
`check_agent_plist` in `scripts/bundle.sh` compares, `plistCheckRefusesAnAgentPlistWithoutTheTemplatesEnvironment`
failed. Both files were put back byte for byte.
