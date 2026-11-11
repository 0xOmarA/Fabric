"""Shows the tests of W15.3's record reader fail under a cheap mutant of what each guards, one mutant at a time, and
puts every file back byte for byte after each:

- R1 to R12, the generator (gen_trace.py): a claimed row keeps the generator's tests (R1) or no record applies (R2); a
  test without a proof leaves no gap (R3); a stale proof counts (R4); an n/a record drops what the design still misses
  (R5); a defect is no proof (R6); a row of another area (R7), an unknown area (R8), a proof without a failed run (R9),
  a mutant of a test file (R10), a defect proof without its entry (R11) and a reference not written as the table
  writes it (R12) are accepted;
- L1 to L10, lint L43 (Trace.pm and L43.pm): the same record problems are accepted (L1 to L6), a stale proof counts
  (L7), and a table that shows other tests (L8), another n/a (L9) or a Gap without the unproved tests (L10) is clean;
- S1 to S5, survivors.py: a documented equivalent counts as a survivor (S1), an earlier run of a mutant is kept over a
  later one (S2), a target without an after report shows zero counts (S3), a before survivor the after sample
  killed is not marked (S4), nor one whose line edits moved (S5).

Run on the tree of commit 2e4034254 (job 1111-104020-1e5e of the machine queue): unmutated, every test passed; each of
the 27 mutants failed each expectation it guards, and every file was put back. (BB-A5's row, which a defect proves,
is the same with or without its record, so R2 is no mutant of it.)

Run from the repository root through the machine queue after `swift build --build-tests` (each mutant runs
`swift test --skip-build`; the generator, L43 and survivors.py are scripts, so a mutant needs no build). The second
argument, when given, is the build's scratch path:

    python3 scripts/trace/proofs/w153-records.py "$PWD" [.build/b]

A guarded expectation is killed when its `#expect` fails, or, for one that reads a generator run, when that run throws
(the test then stops at the throw).
"""
import subprocess, sys, os
W = sys.argv[1]
SCRATCH = ['--scratch-path', sys.argv[2]] if len(sys.argv) > 2 else []
os.chdir(W)
GEN = 'scripts/trace/gen_trace.py'
TRACE = 'scripts/lint/lib/Lint/Trace.pm'
RULE = 'scripts/lint/rules/L43.pm'
SURV = 'scripts/trace/survivors.py'
FILTER = 'TraceRecordGeneratorTests|TraceRecordRuleTests|SurvivorTableTests'
MARKERS = ('Expectation failed: ', 'Caught error: ')
APPLIED = ['rows["BB-A1"]', 'rows["BB-A2"]', 'rows["BB-A3"]']
REFUSAL = ['refusal?.description']
RECORD = ['result.standardOutput']
mutants = [
    ('R1', GEN, "    return cell_of([REF_INDEX[r] for r in entry['tests']]), gap_text(found.missing, kept, found.unrecorded)\n",
     "    return cell_of(found.tests), gap_text(found.missing, kept, found.unrecorded)\n", ['rows["BB-A1"]', 'rows["BB-A2"]']),
    ('R2', GEN, "    if rid in CLAIMS:\n        cell, gap = record_cell(rid, found, na, extras)\n",
     "    if False:\n        cell, gap = record_cell(rid, found, na, extras)\n", APPLIED + ['rows["BB-A4"]']),
    ('R3', GEN, "        if not proofs:\n            unproven.append(ref)\n", "        if not proofs:\n            pass\n", ['rows["BB-A1"]']),
    ('R4', GEN, "        elif all('mutant' in p and stale(p['mutant']) for p in proofs):\n", "        elif False:\n", ['rows["BB-A3"]']),
    ('R5', GEN, "        return 'n/a: ' + entry['na'].strip(), gap_text(found.missing, kept, found.unrecorded)\n",
     "        return 'n/a: ' + entry['na'].strip(), ''\n", ['rows["BB-A4"]']),
    ('R6', GEN, "        proofs = [p for p in entry.get('proof', []) if p.get('test') == ref]\n",
     "        proofs = [p for p in entry.get('proof', []) if p.get('test') == ref and 'mutant' in p]\n", ['rows["BB-A5"]']),
    ('R7', GEN, "            if owner.get(rid) != key:\n", "            if False:\n", REFUSAL),
    ('R8', GEN, "        if key not in areas:\n", "        if False:\n", REFUSAL),
    ('R9', GEN, "                if proof.get('failed') is not True:\n", "                if False:\n", REFUSAL),
    ('R10', GEN, "    elif path.startswith('Tests/') and not path.startswith('Tests/Fixtures/'):\n", "    elif False:\n", REFUSAL),
    ('R11', GEN, "                elif proof.get('test') not in defect_tests:\n", "                elif False:\n", REFUSAL),
    ('R12', GEN, "        return None, '%s: write `%s` as `%s`' % (where, ref, same[0]['ref'])\n", "        return same[0], None\n", REFUSAL),
    ('L1', TRACE, "            if (($owner{$id} // '') ne $key) {", "            if (0) {", RECORD),
    ('L2', TRACE, "        if (!$areas{$key}) {", "        if (0) {", RECORD),
    ('L3', TRACE, " unless is_true($proof->{failed});\n", " unless 1;\n", RECORD),
    ('L4', TRACE, "    } elsif ($path =~ m{^Tests/} && $path !~ m{^Tests/Fixtures/}) {\n", "    } elsif (0) {\n", RECORD),
    ('L5', TRACE, "                if (!$defect_tests{$test}) {", "                if (0) {", RECORD),
    ('L6', TRACE, "                $say->($problem) if defined $problem;\n", "", RECORD),
    ('L7', TRACE, "                    $fresh{$test} = 1 unless stale($root, $proof->{mutant});\n",
     "                    $fresh{$test} = 1;\n", ['changed.standardOutput']),
    ('L8', RULE, '            if (join("\\n", @shown) ne join("\\n", grep { !ref } @{ $claim->{entry}{tests} })) {\n',
     '            if (0) {\n', ['cells.standardOutput']),
    ('L9', RULE, "unless $cell->{kind} eq 'na' && $cell->{reason} eq $want;\n", "unless 1;\n",
     ['gaps.standardOutput', 'cells.standardOutput']),
    ('L10', RULE, " if $shows != @owed || $extra;\n", " if $extra;\n", ['gaps.standardOutput', 'changed.standardOutput']),
    ('S1', SURV, "    if r['outcome'] == 'survived' and key_of(r) in equivalents:\n", "    if False:\n", ['Array(table)']),
    ('S2', SURV, "        rows[key_of(r)] = r\n", "        rows.setdefault(key_of(r), r)\n", ['Array(table)']),
    ('S3', SURV, "    if not later:\n", "    if False:\n", ['Array(table)']),
    ('S5', SURV, "if k[0] == r['file'] and k[2:] == key_of(r)[2:]), None)", "if False), None)",
     ['lines.contains("- `Sources/FabricAlpha/A.swift:3` negate-condition: `a`']),
    ('S4', SURV, "                lines[i] += ' Killed in the after sample (W15.3).'\n", "                pass\n",
     ['lines.contains("- `Sources/FabricAlpha/A.swift:3`']),
]

originals = {path: open(path, encoding='utf-8').read() for path in (GEN, TRACE, RULE, SURV)}


def failures():
    r = subprocess.run(['swift', 'test'] + SCRATCH + ['--skip-build', '--filter', FILTER], capture_output=True, text=True)
    return [line for line in (r.stdout + r.stderr).splitlines() if any(m in line for m in MARKERS)], r.returncode


def kills(expectation, line):
    return any(m in line and expectation in line[line.find(m):] for m in MARKERS)


unmutated, status = failures()
print('unmutated: %d expectations failed, exit %d' % (len(unmutated), status), flush=True)
ok = not unmutated and status == 0
for name, path, old, new, guarded in mutants:
    assert originals[path].count(old) == 1, (name, old)
    try:
        open(path, 'w', encoding='utf-8').write(originals[path].replace(old, new))
        failed, _ = failures()
    finally:
        open(path, 'w', encoding='utf-8').write(originals[path])
    for expectation in guarded:
        killed = any(kills(expectation, line) for line in failed)
        ok = ok and killed
        print('%s: %s -> %s' % (name, expectation, 'killed' if killed else 'SURVIVED'), flush=True)
    others = [line for line in failed if not any(kills(e, line) for e in guarded)]
    if others:
        print('%s: also failed: %s' % (name, '; '.join(line[max(line.find(m) for m in MARKERS):][:80] for line in others)), flush=True)
subprocess.run(['git', 'status', '--short', '--', GEN, TRACE, RULE, SURV])
sys.exit(0 if ok else 1)
