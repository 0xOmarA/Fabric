"""Writes section 15 of docs/TRACE.md (the mutation sample) from the first sample's report and the later parts'
per-target reports in scripts/trace/mutation-sample/ (a second-part report of a target replaces the first sample's;
a third-part report adds to it), then W15.3's per-package before and after table: "before" is that sample, "after" the
reports `w153-<Target>.json` (and `w153-<Target>-<n>.json` for a further run, such as a second seed) of the same folder.
A survivor of the after sample that a W15.3 record (scripts/trace/w153/<area>.json) lists among its equivalents, with
the same file, line, operator, before and after, counts as a documented equivalent, not a survivor.

Run from the repository root (gen_trace.py's header gives the whole pipeline):

    python3 scripts/trace/survivors.py . .build/trace/survivors.md 34 d94947bfc f7dbaade0

The arguments after the output are the second part's minutes and runner commit and the third part's runner commit.
"""
import json, os, re, sys, collections

root, out = sys.argv[1], sys.argv[2]
w = os.path.join(root, 'scripts/trace/mutation-sample')
first = json.load(open(os.path.join(w, 'sample-1.json')))
by_target = collections.OrderedDict()
source = {}
for r in first['mutants']:
    by_target.setdefault(r['target'], []).append(r)
    source[r['target']] = 1
for part in (2, 3):
    for name in sorted(os.listdir(w)):
        m = re.match(r'^sample-%d-(\w+)\.json$' % part, name)
        if not m:
            continue
        data = json.load(open(os.path.join(w, name)))
        if part == 2 or m.group(1) not in by_target:
            by_target[m.group(1)] = []
        by_target[m.group(1)] += data['mutants']
        source[m.group(1)] = part
targets = sorted(t for t in os.listdir(os.path.join(root, 'Sources')) if os.path.isdir(os.path.join(root, 'Sources', t)))
minutes = sys.argv[3] if len(sys.argv) > 3 else '?'
commit = sys.argv[4] if len(sys.argv) > 4 else '?'
third = sys.argv[5] if len(sys.argv) > 5 else None


def tests_of(target, rows):
    if source.get(target) == 1:
        return '`%sTests`' % target
    parts = []
    for row in rows:
        for pair in row.get('selection') or []:
            suite, pattern = pair.split(':', 1)
            names = sorted(set(re.findall(r'(Fabric\w*Tests)\)?\\\.', pattern)))
            narrowed = re.search(r'\(\?:([A-Za-z|]+)\)\\\.swift:', pattern)
            text = ', '.join('`%s`' % n for n in names)
            if narrowed:
                text += ' (%d suites)' % (narrowed.group(1).count('|') + 1)
            parts.append('%s in %s' % (text, suite))
        if parts:
            break
    return '; '.join(parts) if parts else 'none'


def count(rows, kind):
    return sum(1 for r in rows if r['outcome'] == kind)


lines = [
    'First sample (W15.1, 2026-11-09, runner and tree of commit 5ef44cb9b): seed 1, one file per target and one mutant '
    'per file, over the 34 Sources targets that have their own test target (`scripts/mutate.sh --target <T>... '
    '--files-per-target 1 --per-file 1 --seed 1`; 58 minutes on this Mac, the baselines included), each mutant tested '
    'by `swift test --filter` over its target\'s own test target.',
    '',
    'Second part (after review, runner of commit %s, the same seed and counts, one run per target; %s minutes): the 12 '
    'targets without a test target of their own, each mutant tested by what `scripts/affected.py --paths <file>` selects '
    'for a change of its file, and FabricUI again, whose `FabricUITests` the runner now runs through `scripts/test.sh ui` '
    'as the ui suite does (the first sample\'s plain `swift test` call failed unmutated, so its mutant was not tried). '
    'The rows below of those 13 targets are the second part\'s. A target without its own test target is tested by what '
    'the area map selects: a change of a test-support module runs only the areas that name it, so a survivor there '
    'survived those tests, not every suite that imports the module.' % (commit, minutes),
    '',
] + ([
    'Third part (runner of commit %s; 11 minutes): delete-statement now also empties the call of a one-line switch arm '
    '(`case .agent: AgentRole.run()` becomes `case .agent: break`), the only kind of statement `Sources/Fabric/main.swift` '
    'holds, so Fabric has a mutant; and FabricUI and FabricTestServer, whose seed-1 mutants did not compile (a removed '
    'value left a bound name unused, which the warnings-as-errors build refuses), were sampled once more with seed 2. '
    'Their rows count both runs.' % third,
    '',
] if third else []) + [
    'A hang is a mutant whose tests ran past three times its selection\'s baseline plus 60 s, so its tests did not pass; '
    'it counts with the killed ones. A survivor is a mutant its owning tests passed: W15.3 kills each with a test or a '
    'stronger assertion, or documents it as equivalent, and records the after counts here.',
    '',
    '| Target | Mutants | Killed | Survived | Not viable | Hangs | Not run | Tests run |',
    '|--------|---------|--------|----------|------------|-------|---------|-----------|',
]
total = collections.Counter()
notes = []
for target in targets:
    rows = by_target.get(target)
    if rows is None:
        lines.append('| %s | not sampled | | | | | | |' % target)
        continue
    c = {k: count(rows, k) for k in ('killed', 'survived', 'not-viable', 'hang')}
    notrun = count(rows, 'no-tests') + count(rows, 'baseline-failed')
    lines.append('| %s | %d | %d | %d | %d | %d | %d | %s |' % (target, len(rows), c['killed'], c['survived'], c['not-viable'],
                                                           c['hang'], notrun, tests_of(target, rows)))
    total.update(c)
    total['all'] += len(rows)
    total['notrun'] += notrun
    for r in rows:
        if r['outcome'] == 'no-tests':
            notes.append('%s (`%s:%d`): not run, %s.' % (target, r['file'], r['line'], r.get('note', 'no owning tests')))
        if r['outcome'] == 'baseline-failed':
            notes.append('%s: its owning tests failed unmutated, so its mutant was not tried.' % target)
    if not rows:
        notes.append('%s: no mutant; its one file, `Sources/Fabric/main.swift`, is the dispatch template of BB 1.4.1, '
                     'whose statements are the arms of one `switch`, which no operator mutates; '
                     '`checkedInDispatchFileIsByteIdenticalToTheTemplate` and lint L15 fail on any edit of it.' % target
                     if target == 'Fabric' else '%s: no mutant site in its sampled file.' % target)
lines.append('| All | %d | %d | %d | %d | %d | %d | |' % (total['all'], total['killed'], total['survived'], total['not-viable'],
                                                     total['hang'], total['notrun']))
lines.append('')
survivors = [r for rows in by_target.values() for r in rows if r['outcome'] == 'survived']
lines.append('The survivors, W15.3\'s list (%d):' % len(survivors))
lines.append('')
for r in sorted(survivors, key=lambda r: (r['file'], r['line'])):
    before = r['before'] if len(r['before']) <= 90 else r['before'][:87] + '...'
    if r['after'] == '':
        text = '`%s` removed' % before
    else:
        after = r['after'] if len(r['after']) <= 90 else r['after'][:87] + '...'
        text = '`%s` -> `%s`' % (before, after)
    lines.append('- `%s:%d` %s: %s' % (r['file'], r['line'], r['operator'], text))
if notes:
    lines.append('')
    lines.append('Not run or without a mutant:')
    lines.append('')
    lines += ['- ' + n for n in notes]


# ---------------------------------------------------------------------------------------------------------------
# W15.3: the after sample, beside the before counts of each target.
def key_of(r):
    return (r['file'], r['line'], r['operator'], r['before'], r['after'])


after = collections.OrderedDict()
runs = []
for name in os.listdir(w):
    m = re.match(r'^w153-([A-Za-z0-9]+)(?:-(\d+))?\.json$', name)
    if m:
        runs.append((m.group(1), int(m.group(2) or 1), name))
# A target's runs in order, `w153-<Target>.json` first, then `-2`, `-3`: a later run of a mutant replaces its outcome.
for target, _, name in sorted(runs):
    rows = after.setdefault(target, collections.OrderedDict())
    for r in json.load(open(os.path.join(w, name)))['mutants']:
        rows[key_of(r)] = r
equivalents = {}
folder = os.path.join(root, 'scripts/trace/w153')
for name in sorted(os.listdir(folder)) if os.path.isdir(folder) else []:
    if name.endswith('.json'):
        for e in json.load(open(os.path.join(folder, name))).get('equivalents', []):
            equivalents[key_of(e)] = dict(e, area=name[:-5])


def outcome_after(r):
    if r['outcome'] == 'survived' and key_of(r) in equivalents:
        return 'equivalent'
    return r['outcome']


def text_of(r):
    before = r['before'] if len(r['before']) <= 90 else r['before'][:87] + '...'
    if r['after'] == '':
        return '`%s:%d` %s: `%s` removed' % (r['file'], r['line'], r['operator'], before)
    after_text = r['after'] if len(r['after']) <= 90 else r['after'][:87] + '...'
    return '`%s:%d` %s: `%s` -> `%s`' % (r['file'], r['line'], r['operator'], before, after_text)


for i, line in enumerate(lines):
    # Each survivor of the before sample says what became of it: killed in the after sample, or an equivalent.
    for r in survivors:
        if line == '- ' + text_of(r):
            # The same mutant, also where edits above it moved its line.
            later = next((x for rows in after.values() for k, x in rows.items() if k == key_of(r)), None) or next(
                (x for rows in after.values() for k, x in rows.items() if k[0] == r['file'] and k[2:] == key_of(r)[2:]), None)
            if later and later['outcome'] in ('killed', 'hang'):
                lines[i] += ' Killed in the after sample (W15.3).'
            elif key_of(r) in equivalents:
                lines[i] += ' A documented equivalent (W15.3, %s).' % equivalents[key_of(r)]['area']
lines += [
    '',
    'Before and after (W15.3): each target sampled again after its area\'s tests landed, with the first sample\'s '
    'seed and counts and each of its survivors\' files named (`scripts/mutate.sh --target <T> --files-per-target 1 '
    '--per-file 1 --seed 1 <files>`; FabricUI and FabricTestServer also with seed 2), its reports '
    '`scripts/trace/mutation-sample/w153-<Target>.json`. Before is the sample above. A survivor that a W15.3 record '
    'documents as equivalent (the same mutant, with the reason no test can tell it apart) counts apart.',
    '',
    '| Target | Mutants before | Survived before | Mutants after | Killed after | Survived after | Equivalent | Not viable after | Hangs after | Not run after |',
    '|--------|----------------|-----------------|---------------|--------------|----------------|------------|------------------|-------------|---------------|',
]
tally = collections.Counter()
open_after = []
for target in targets:
    rows = by_target.get(target)
    before_cells = ('not sampled', '') if rows is None else (str(len(rows)), str(count(rows, 'survived')))
    later = list(after.get(target, {}).values())
    if not later:
        lines.append('| %s | %s | %s | not sampled yet | | | | | | |' % ((target,) + before_cells))
        continue
    kinds = collections.Counter(outcome_after(r) for r in later)
    notrun = kinds['no-tests'] + kinds['baseline-failed']
    lines.append('| %s | %s | %s | %d | %d | %d | %d | %d | %d | %d |' % (
        (target,) + before_cells + (len(later), kinds['killed'], kinds['survived'], kinds['equivalent'],
                                    kinds['not-viable'], kinds['hang'], notrun)))
    tally.update(kinds)
    tally['all'] += len(later)
    tally['targets'] += 1
    open_after += [r for r in later if outcome_after(r) == 'survived']
lines.append('| All | %d | %d | %d | %d | %d | %d | %d | %d | %d |' % (
    sum(len(rows) for rows in by_target.values()), sum(count(rows, 'survived') for rows in by_target.values()),
    tally['all'], tally['killed'], tally['survived'], tally['equivalent'], tally['not-viable'], tally['hang'],
    tally['no-tests'] + tally['baseline-failed']))
lines += ['', 'Survivors of the after sample that no record documents (%d of %d targets sampled again):'
          % (len(open_after), tally['targets']), '']
lines += ['- ' + text_of(r) for r in sorted(open_after, key=lambda r: (r['file'], r['line']))] or ['- none']
if equivalents:
    lines += ['', 'Documented equivalents (%d):' % len(equivalents), '']
    lines += ['- %s (%s): %s' % (text_of(e), e['area'], re.sub(r'\s+', ' ', e['why']).strip())
              for e in sorted(equivalents.values(), key=lambda e: (e['file'], e['line']))]
open(out, 'w').write('\n'.join(lines) + '\n')
print('\n'.join(lines))
