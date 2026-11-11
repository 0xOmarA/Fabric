"""Builds docs/TRACE.md from the generated sections and the outro, with the work-list counts and the mutation sample.

Run from the repository root after dump.pl, gen_trace.py and survivors.py (gen_trace.py's header gives the steps):

    python3 scripts/trace/fill.py .
"""
import json, os, re, sys, collections
root = sys.argv[1]
w = os.path.join(root, '.build/trace')
here = os.path.dirname(os.path.abspath(__file__))
gen = open(os.path.join(w, 'TRACE.gen.md'), encoding='utf-8').read()
outro = open(os.path.join(here, 'outro.md'), encoding='utf-8').read()
stats = json.load(open(os.path.join(w, 'stats.json')))

rows = collections.OrderedDict()
section = None
for line in gen.split('\n'):
    m = re.match(r'^## (\d+)\. (.*)$', line)
    if m:
        section = f'{m.group(1)}. {m.group(2).split(":")[0].split(" (")[0]}'
        rows[section] = collections.Counter()
        continue
    if section and line.startswith('| ') and not line.startswith('| Row ') and not line.startswith('|---'):
        cells = [c.strip() for c in line.strip().strip('|').split('|')]
        if len(cells) < 4:
            continue
        c = rows[section]
        c['rows'] += 1
        if cells[2] == 'none':
            c['none'] += 1
        elif cells[2].startswith('n/a'):
            c['na'] += 1
        else:
            c['tests'] += 1
        if cells[3].startswith('W15.3'):
            c['w153'] += 1
        if cells[3].startswith('W15.2'):
            c['w152'] += 1
lines = ['| Section | Rows | With tests | n/a | No test yet | W15.3 gaps | W15.2 gaps |',
         '|---------|------|------------|-----|-------------|------------|------------|']
total = collections.Counter()
for name, c in rows.items():
    lines.append(f"| {name} | {c['rows']} | {c['tests']} | {c['na']} | {c['none']} | {c['w153']} | {c['w152']} |")
    total.update(c)
lines.append(f"| All | {total['rows']} | {total['tests']} | {total['na']} | {total['none']} | {total['w153']} | {total['w152']} |")
g = stats['gaps']
lines.append('')
lines.append('The W15.3 gaps by kind (a row can have more than one): '
             f"{g.get('no test', 0)} rows with no test; "
             f"{g.get('names a test that no file declares', 0)} rows whose document names a test that no file declares; "
             f"{g.get('tests found by a doc comment', 0)} rows with a test found by a doc comment that cites the id; "
             f"{g.get('tests of a row the text mentions', 0)} rows with a test of a row their text only mentions; "
             f"{g.get('tests found by search or name', 0)} rows with a test a name, symbol or endpoint-type search found; "
             f"{g.get('operation with only generic tests', 0)} operations that only the generic manifest and example tests reach; "
             f"{g.get('only the lint half traced', 0)} rule whose lint half alone is traced; "
             f"{g.get('mapped by hand', 0)} rows whose tests this trace took from other rows by hand (REQUIREMENTS.md's requirements, BB 0.1's design rules, BB-A20 for four graph rules, and DC 18.3's timeline window for BB 9.1's); "
             f"{g.get('report scenario no test records', 0)} rows whose design names a report scenario that no test of the suite it names records; "
             f"{g.get('variant no test declares', 0)} row whose test cell names a variant of another row's test that no test declares; "
             f"{g.get('test cell names no test', 0)} PN 2.3 modes whose test cell names no test (\"DC tests\", \"FabricBench\", \"backbone\"); "
             f"{g.get('owes a test', 0)} rows whose design says a test is still owed (a budget's count test, or the test a package it names owes)"
             + (f"; {g['only report tests']} budgets that only report tests reach" if g.get('only report tests') else '')
             + f"; {g.get('found by the setting', 0)} row whose tests were found by the setting it states.")
records = stats.get('records', {})
if records:
    claimed = sum(c.get('claimed', 0) for c in records.values())
    closed = sum(c.get('closed', 0) for c in records.values())
    lines.append('')
    lines.append(f"W15.3's records (scripts/trace/w153/) claim {claimed} rows and close {closed} of them ("
                 + ', '.join(f"{key} {c.get('closed', 0)} of {c.get('claimed', 0)}" for key, c in sorted(records.items()))
                 + f"); {g.get('record without proof', 0)} rows list a test without a proof yet and "
                 f"{g.get('stale proof', 0)} a test whose proof no longer matches its file.")
counts = '\n'.join(lines)
design = stats.get('designCited', {})
cited = '%d doc-comment citations of %d of DESIGN.md\'s component numbers' % (sum(design.values()), len(design))

survivors = open(os.path.join(w, 'survivors.md'), encoding='utf-8').read().strip()
text = gen.rstrip('\n') + '\n' + outro.replace('@COUNTS@', counts).replace('@SURVIVORS@', survivors).replace('@DESIGNCITED@', cited)
open(os.path.join(root, 'docs/TRACE.md'), 'w', encoding='utf-8').write(text)
print(counts)
