#!/usr/bin/env python3
"""The breakage runner of PLAN W15.1: samples mutants of Sources files, runs the owning tests on each and lists every
survivor (scripts/mutate.sh runs this file; see its header for the options).

A mutant is one small edit of one Swift file of `Sources/` by one of seven operators: delete a call or statement,
negate a condition, swap a comparison, return early or a default, drop a write in a transaction, skip a cancellation
check, reorder two awaits. The runner applies one mutant at a time in the working tree, builds, runs the tests of the
file's target and puts the file back byte for byte. A mutant that does not build is not viable; one the tests pass is
a survivor, the work list of W15.3.

The tests that own a file are its target's own test target (`<Target>Tests`), run in the suite of scripts/test.sh
that runs that target; a target without one (an executable, a test-support module) gets the tests a change of the
file selects, as `scripts/affected.py --paths <file>` maps it (the package graph, the run-time edges, the area map
and the self-tests of test-support modules). `unit` selections run as one `swift test --filter` call; the other
suites through `scripts/test.sh <suite> -- --filter <pattern>`, which gives them their servers, peers and
environment.

Every file it changes is copied into `.build/mutate/journal/` (with fsync) before the change, with the digest of the
mutant that is about to replace it, and the copy goes only once the file is back. SIGINT, SIGTERM and SIGHUP restore
before the runner exits; a run killed with SIGKILL leaves the journal, and the next run (or `--restore`) restores
first. A file is put back only while it still holds the runner's mutant: one that changed since (edited, checked out,
merged or deleted) is left as it is and named, its journal entry kept, and the runner stops with status 3. `--list`
changes nothing and refuses while the journal holds a file. Everything the runner writes stays in the repository it
runs on: the journal, the report, the run lock and the commands' TMPDIR are under `.build/mutate/`, and it refuses a
path that resolves outside `Sources/` of that repository.

Standard library only; runs under the system python (`/usr/bin/python3 -I`), 3.9 or later.
"""

import argparse
import fcntl
import hashlib
import json
import os
import random
import re
import shlex
import signal
import subprocess
import sys
import time

OPERATORS = [
    'delete-statement', 'negate-condition', 'swap-comparison', 'return-early-or-default', 'drop-write',
    'skip-cancellation', 'reorder-awaits',
]

EXIT_SURVIVORS = 1
EXIT_BASELINE = 2
EXIT_JOURNAL = 3
EXIT_USAGE = 64
EXIT_INTERNAL = 70

# The suites of scripts/test.sh that run a test target whole (`run_suite`); every other test target runs in `unit`.
SUITE_OF = {'FabricUITests': 'ui', 'FabricAppRoleTests': 'ui', 'FabricIntegrationTests': 'integration',
            'FabricInteropTests': 'interop', 'FabricSystemTests': 'system'}
# Test targets that no default suite runs (scripts/test.sh design, platform): never a mutant's owner.
GATED = {'FabricDesignTests', 'FabricPlatformChecks'}


class UsageError(Exception):
    """A bad argument or a path the runner refuses; exit 64."""


class JournalError(Exception):
    """The journal holds files the runner will not touch now; exit 3."""


class JournalConflict(JournalError):
    """Journalled files that no longer hold the runner's mutant (edited, checked out, merged or deleted since), so
    the runner leaves them and their journal entries as they are rather than write its originals over them."""

    def __init__(self, journal, refused, restored=()):
        self.restored = list(restored)
        folder = os.path.relpath(journal.folder, journal.root)
        lines = ['%s no longer holds the mutant the runner put in it, so it is left as it is; its original before '
                 'the mutant is %s' % (rel, os.path.join(folder, entry['original'])) for rel, entry in refused]
        lines.append('keep what %s should hold, then delete %s' % ('it' if len(refused) == 1 else 'they', folder))
        super().__init__('\nmutate: '.join(lines))


class Interrupted(Exception):
    """A signal arrived; the run restores its files and exits with 128 plus the signal's number."""

    def __init__(self, number):
        super().__init__(number)
        self.number = number


# ---------------------------------------------------------------------------------------------------------------
# Swift text: a code view that keeps every column, with comments and the contents of string literals blanked.

def code_view(lines):
    """The lines with comments and string contents replaced by spaces, so every match has the original's columns.
    Block comments nest and carry over lines; `\"\"\"` strings carry over lines; raw strings (`#"..."#`) end at their
    own delimiter; an interpolation inside a string is blanked with it."""
    out = []
    depth = 0
    string = None  # None, or (closing delimiter, multi-line)
    for line in lines:
        chars = list(line)
        i, n = 0, len(line)
        while i < n:
            if depth:
                if line.startswith('*/', i):
                    depth -= 1
                    chars[i] = chars[i + 1] = ' '
                    i += 2
                    continue
                if line.startswith('/*', i):
                    depth += 1
                    chars[i] = chars[i + 1] = ' '
                    i += 2
                    continue
                chars[i] = ' '
                i += 1
                continue
            if string:
                close, raw = string
                if not raw and line[i] == '\\':
                    chars[i] = ' '
                    if i + 1 < n:
                        chars[i + 1] = ' '
                    i += 2
                    continue
                if line.startswith(close, i):
                    i += len(close)
                    string = None
                    continue
                chars[i] = ' '
                i += 1
                continue
            if line.startswith('//', i):
                for k in range(i, n):
                    chars[k] = ' '
                break
            if line.startswith('/*', i):
                depth = 1
                chars[i] = chars[i + 1] = ' '
                i += 2
                continue
            match = re.match(r'(#*)("""|")', line[i:])
            if match and (match.group(1) or line[i] == '"'):
                hashes, quote = match.group(1), match.group(2)
                string = (quote + hashes, bool(hashes))
                i += len(match.group(0))
                continue
            i += 1
        if string and string[0].startswith('"') and not string[0].startswith('"""'):
            string = None  # a single-line literal never carries over
        out.append(''.join(chars))
    return out


KEYWORD_START = re.compile(
    r'^(let|var|return|throw|break|continue|fallthrough|case|default|guard|if|else|for|while|repeat|switch|import|func|'
    r'init|deinit|class|struct|enum|extension|protocol|actor|typealias|defer|do|catch|where|private|public|package|'
    r'internal|fileprivate|static|override|final|lazy|weak|unowned|nonisolated|mutating|convenience|required|'
    r'associatedtype|subscript|some|any|in|get|set|willSet|didSet|yield)\b')
STATEMENT = re.compile(r'^(?:try!?\s+|await\s+)*(?:[A-Za-z_][A-Za-z0-9_]*|self)(?:\??\.[A-Za-z_][A-Za-z0-9_]*|\(|\[)')
ASSIGNMENT = re.compile(r'^(?:self\.)?[A-Za-z_][A-Za-z0-9_.\[\]]*\s*(?:=|\+=|-=|\*=|/=|\|=|&=)\s*\S')
OPEN_ENDING = re.compile(r'(?:[,(\[{=+\-*/%&|^<>!?:.]|\bin|\belse|\btry|\bawait)\s*$')
CONTINUATION = re.compile(r'^\s*(?:\.|\?\?|&&|\|\||[+\-*/%]=?\s|==|!=|<=|>=|\)|\]|else\b|catch\b)')
COMPARISONS = {'==': '!=', '!=': '==', '<=': '<', '>=': '>', '<': '<=', '>': '>='}
WRITE_RECEIVERS = r'(?:txn|tx|transaction|writer|write)'


def balanced(text):
    """Whether parentheses, brackets and braces of a code-view text close within it."""
    depth = 0
    for char in text:
        if char in '([{':
            depth += 1
        elif char in ')]}':
            depth -= 1
            if depth < 0:
                return False
    return depth == 0


def top_level_comma(text):
    depth = 0
    for char in text:
        if char in '([{':
            depth += 1
        elif char in ')]}':
            depth -= 1
        elif char == ',' and depth == 0:
            return True
    return False


def statement_end(code, start):
    """The last line of the statement that starts on `start` (parentheses balance there), or None."""
    depth = 0
    for index in range(start, min(len(code), start + 40)):
        for char in code[index]:
            if char in '([{':
                depth += 1
            elif char in ')]}':
                depth -= 1
        if depth == 0:
            return index
        if depth < 0:
            return None
    return None


def block_end(code, start):
    """The line that closes the first brace opened on `start`, or None."""
    depth, opened = 0, False
    for index in range(start, min(len(code), start + 60)):
        for char in code[index]:
            if char == '{':
                depth += 1
                opened = True
            elif char == '}':
                depth -= 1
        if opened and depth == 0:
            return index
        if depth < 0:
            return None
    return None


def next_code(code, index):
    for k in range(index + 1, len(code)):
        if code[k].strip():
            return code[k]
    return ''


def previous_code(code, index):
    for k in range(index - 1, -1, -1):
        if code[k].strip():
            return code[k]
    return ''


def is_whole_statement(code, start, end):
    """Whether lines start..end hold one whole statement: the line before ends one and the line after starts one."""
    before = previous_code(code, start).rstrip()
    if before and OPEN_ENDING.search(before) and not before.endswith('{'):
        return False
    if before.endswith('(') or before.endswith('['):
        return False
    after = next_code(code, end)
    if CONTINUATION.match(after):
        return False
    last = code[end].rstrip()
    if OPEN_ENDING.search(last) or last.endswith('{'):
        return False
    return True


CONTROL = re.compile(r'^(?:\}\s*)?(?:if|guard|else|for|while|switch|do|catch|defer|repeat|get|set|willSet|didSet|case|'
                     r'default|deinit|subscript)\b')
INIT_DECL = re.compile(r'^(?:(?:private|fileprivate|internal|package|public|override|convenience|required|nonisolated|'
                       r'@\w+)\s+)*init[?!]?\s*[(<]')
TYPE_DECL = re.compile(r'\b(?:struct|class|enum|extension|actor|protocol)\s+[A-Za-z_]')
FUNC_DECL = re.compile(r'^(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:private|fileprivate|internal|package|public|static|class|'
                       r'override|final|mutating|nonisolated|isolated|consuming|borrowing|@\w+)\s+)*func\s+[A-Za-z_]')
COMPUTED = re.compile(r'^(?:(?:private|fileprivate|internal|package|public|static|class|override|final|'
                      r'nonisolated|@\w+)\s+)*var\s+[A-Za-z_][A-Za-z0-9_]*\s*:\s*([^=]+?)\s*$')


def function_scopes(code):
    """Per line, (the return type of the innermost function or computed property whose body holds it, or None in a
    closure or outside any; whether the line is inside a body of code, a function's, a closure's or a block's, rather
    than directly in a type), and the lines whose last character opens a function body, with that function's type."""
    kinds = []  # stack of (kind, type): 'func', 'type', 'block', 'closure'
    per_line = []
    opens = {}
    signature = None
    for index, text in enumerate(code):
        stripped = text.strip()
        current, in_body, in_init = None, False, False
        for kind, value in reversed(kinds):
            if kind == 'type':
                break
            in_body = True
            if kind == 'closure':
                break
            if kind == 'init':
                in_init = True
                break
            if kind == 'func':
                current = value
                break
        per_line.append((current, in_body, in_init))
        # A signature without its body's brace continues on the next lines; a line that closes a scope ends it (a
        # protocol's requirements have no body).
        if signature is None and (FUNC_DECL.match(stripped) or INIT_DECL.match(stripped)) and '{' not in stripped \
                and '}' not in stripped:
            signature = stripped
            continue
        if signature is not None and '{' not in stripped and '}' not in stripped:
            signature += ' ' + stripped
            continue
        last = len(text.rstrip()) - 1
        for column, char in enumerate(text):
            if char == '{':
                head = text[:column].strip()
                whole = (signature + ' ' + head) if signature is not None else head
                if INIT_DECL.match(whole):
                    kinds.append(('init', None))
                elif (FUNC_DECL.match(whole) or (signature is not None)) and column == last:
                    returned = re.search(r'->\s*(.+?)\s*(?:where\b.*)?$', whole)
                    rtype = returned.group(1).strip() if returned else 'Void'
                    kinds.append(('func', rtype))
                    opens[index] = rtype
                elif TYPE_DECL.search(head) and not head.endswith('in'):
                    kinds.append(('type', None))
                elif COMPUTED.match(head) and column == last:
                    kinds.append(('func', COMPUTED.match(head).group(1)))
                elif CONTROL.match(head):
                    kinds.append(('block', None))
                else:
                    kinds.append(('closure', None))
                signature = None
            elif char == '}':
                if kinds:
                    kinds.pop()
        signature = None
    return per_line, opens


def default_of(rtype):
    """The default a `return` of type `rtype` is mutated to, or None for a type with no plain default."""
    rtype = rtype.strip()
    if rtype.endswith('?'):
        return 'nil'
    if rtype == 'Bool':
        return 'false'
    if re.match(r'^(?:U?Int(?:8|16|32|64)?|Double|Float|CGFloat|TimeInterval)$', rtype):
        return '0'
    if rtype == 'String':
        return '""'
    if re.match(r'^\[[^:\]]+\]$', rtype) or rtype.startswith('Set<'):
        return '[]'
    if re.match(r'^\[[^\]]+:[^\]]+\]$', rtype):
        return '[:]'
    return None


def sites(lines):
    """Every mutant of a file, as dicts { operator, line (1-based), edits: [(index, new text)], before, after }."""
    code = code_view(lines)
    found = []
    scoped, opens = function_scopes(code)
    scopes = [current for current, _, _ in scoped]
    bodies = [in_body for _, in_body, _ in scoped]
    inits = [in_init for _, _, in_init in scoped]

    def implicit_return(index):
        # The only statement of a body that returns a value is its result: deleting it never compiles.
        before, after = previous_code(code, index).rstrip(), next_code(code, index).strip()
        return before.endswith('{') and after.startswith('}') and scopes[index] not in ('Void', '()')

    def add(operator, index, edits, before, after):
        found.append({'operator': operator, 'line': index + 1, 'edits': edits, 'before': before, 'after': after})

    for index, text in enumerate(code):
        stripped = text.strip()
        if not stripped:
            continue
        indent = lines[index][:len(lines[index]) - len(lines[index].lstrip())]
        original = lines[index]

        # skip-cancellation: a cancellation check that goes away: `try Task.checkCancellation()`, a `guard
        # !Task.isCancelled else { ... }` with its else block, or `Task.isCancelled` read as false in an `if` (where the
        # compiler, which treats warnings as errors here, does not call the branch unreachable).
        if re.match(r'^try\s+(?:Task\.)?checkCancellation\(\)\s*$', stripped):
            add('skip-cancellation', index, [(index, indent)], original.strip(), '')
        if re.match(r'^guard\s+!Task\.isCancelled\s+else\s*\{', stripped):
            end = block_end(code, index)
            if end is not None and is_whole_statement(code, index, end):
                edits = [(k, indent if k == index else '') for k in range(index, end + 1)]
                add('skip-cancellation', index, edits, original.strip(), '')
        if re.match(r'^(?:\}\s*else\s+)?if\s', stripped):
            for match in re.finditer(r'(?<!!)\bTask\.isCancelled\b', text):
                new = original[:match.start()] + 'false' + original[match.end():]
                add('skip-cancellation', index, [(index, new)], original.strip(), new.strip())

        # drop-write: a write statement on a transaction (`try txn.execute(...)`, or a helper handed `&txn`).
        if re.match(r'^try\s+(?:await\s+)?(?:(?:' + WRITE_RECEIVERS + r'\.|self\.)?execute\(|[A-Za-z_][\w.]*\(.*&' + WRITE_RECEIVERS + r'\b)', stripped):
            end = statement_end(code, index)
            if end is not None and is_whole_statement(code, index, end):
                edits = [(k, indent if k == index else '') for k in range(index, end + 1)]
                add('drop-write', index, edits, original.strip(), '')

        # delete-statement: a call or an assignment that is a whole statement on its line.
        if (not KEYWORD_START.match(stripped) and stripped[0] not in '}{)].#@' and balanced(stripped)
                and (STATEMENT.match(stripped) or ASSIGNMENT.match(stripped)) and bodies[index]
                and not re.match(r'^try\s+(?:Task\.)?checkCancellation\(\)', stripped)
                and not re.match(r'^try\s+(?:await\s+)?(?:(?:' + WRITE_RECEIVERS + r'|self)\.)?execute\(', stripped)
                and is_whole_statement(code, index, index) and '{' not in stripped
                and not implicit_return(index) and not (inits[index] and ASSIGNMENT.match(stripped))):
            add('delete-statement', index, [(index, indent)], original.strip(), '')

        # delete-statement in a one-line switch arm: `case .agent: AgentRole.run()` becomes `case .agent: break`,
        # which keeps the arm (a switch must stay exhaustive) without its call. An assignment arm is left alone: it
        # mostly initialises a constant every arm sets, so its deletion would not compile.
        arm = re.match(r'^(\s*(?:case\s[^:]*|default)\s*:\s*)(\S.*?)\s*$', text)
        if arm:
            statement = arm.group(2)
            if (not KEYWORD_START.match(statement) and statement[0] not in '}{)].#@' and balanced(statement)
                    and '{' not in statement and STATEMENT.match(statement) and not ASSIGNMENT.match(statement)
                    and is_whole_statement(code, index, index)):
                new = original[:arm.end(1)] + 'break'
                add('delete-statement', index, [(index, new)], original.strip(), new.strip())

        # negate-condition: the one clause of an if, guard or while.
        cond = re.match(r'^(\s*(?:\}\s*else\s+)?if\s+)(.+?)(\s*\{\s*)$', text) or \
            re.match(r'^(\s*guard\s+)(.+?)(\s+else\s*\{.*)$', text) or \
            re.match(r'^(\s*while\s+)(.+?)(\s*\{\s*)$', text)
        if cond:
            clause = cond.group(2)
            if (not re.match(r'^(?:let|var|case)\b|#available|#unavailable', clause.strip())
                    and not top_level_comma(clause) and balanced(clause) and not re.search(r'\b(?:let|var|case)\s', clause)):
                start, end = cond.start(2), cond.end(2)
                new = original[:start] + '!(' + original[start:end] + ')' + original[end:]
                add('negate-condition', index, [(index, new)], original.strip(), new.strip())

        # swap-comparison: one binary comparison with spaces on both sides, outside declarations (whose `where`
        # clauses compare types).
        declaration = FUNC_DECL.match(stripped) or TYPE_DECL.match(stripped) or INIT_DECL.match(stripped) \
            or re.match(r'^(?:typealias|associatedtype)\b', stripped)
        for match in ([] if declaration else re.finditer(r'(?<=\s)(==|!=|<=|>=|<|>)(?=\s)', text)):
            token = match.group(1)
            if text[match.start() - 2:match.start()] in ('==', '!=') or text[match.end():match.end() + 1] == '=':
                continue
            new = original[:match.start()] + COMPARISONS[token] + original[match.end():]
            add('swap-comparison', index, [(index, new)], original.strip(), new.strip())

        # return-early-or-default: `return;` first in a function returning nothing, or a plain default returned.
        if index in opens and opens[index] in ('Void', '()'):
            # `if true { return }`: the compiler, which treats warnings as errors here, calls the code after a plain
            # `return` unreachable, but not the code after a literal condition.
            new = original.rstrip() + ' if true { return }'
            add('return-early-or-default', index, [(index, new)], original.strip(), new.strip())
        ret = re.match(r'^(\s*return\s+)(.+?)\s*$', text)
        if ret and scopes[index] and balanced(ret.group(2)) and not OPEN_ENDING.search(text.rstrip()) \
                and not CONTINUATION.match(next_code(code, index)):
            default = default_of(scopes[index])
            value = original[ret.start(2):ret.end(2)].strip()
            if default is not None:
                if scopes[index] == 'Bool' and value == 'false':
                    default = 'true'
                if value != default:
                    new = original[:ret.start(2)] + default + original[ret.end(2):]
                    add('return-early-or-default', index, [(index, new)], original.strip(), new.strip())

    # reorder-awaits: two adjacent whole statements at one indentation, each awaiting, the second not using what the
    # first declares.
    for index in range(len(code) - 1):
        first, second = code[index], code[index + 1]
        if not first.strip() or not second.strip():
            continue
        lead_first = len(first) - len(first.lstrip())
        lead_second = len(second) - len(second.lstrip())
        if lead_first != lead_second or not bodies[index] or not bodies[index + 1]:
            continue
        if not re.search(r'\bawait\b', first) or not re.search(r'\bawait\b', second):
            continue
        one, two = first.strip(), second.strip()
        if re.match(r'^(?:return|guard|if|case|default|defer|\}|\{|for|while|switch|else)\b', one) or \
                re.match(r'^(?:return|guard|if|case|default|defer|\}|\{|for|while|switch|else)\b', two):
            continue
        if not balanced(one) or not balanced(two) or '{' in one or '{' in two:
            continue
        if not is_whole_statement(code, index, index) or not is_whole_statement(code, index + 1, index + 1):
            continue
        declared = re.match(r'^(?:let|var)\s+\(?([A-Za-z_][A-Za-z0-9_, ]*)', one)
        if declared and any(re.search(r'\b%s\b' % re.escape(name.strip()), two) for name in declared.group(1).split(',') if name.strip()):
            continue
        add('reorder-awaits', index, [(index, lines[index + 1]), (index + 1, lines[index])],
            lines[index].strip() + ' / ' + lines[index + 1].strip(), lines[index + 1].strip() + ' / ' + lines[index].strip())
    return found


# ---------------------------------------------------------------------------------------------------------------
# The repository: paths, sampling, owning tests.

def inside(path, folder):
    path, folder = os.path.realpath(path), os.path.realpath(folder)
    return path == folder or path.startswith(folder + os.sep)


def resolve_inputs(root, inputs):
    """The Swift files of Sources/ the arguments name (files or folders), as repository-relative paths in order.
    A path outside the repository's Sources/, also through a symbolic link, is refused."""
    sources = os.path.join(root, 'Sources')
    files = []
    for given in inputs:
        absolute = given if os.path.isabs(given) else os.path.join(root, given)
        if not os.path.exists(absolute):
            raise UsageError('%s does not exist' % given)
        if not inside(absolute, sources):
            raise UsageError('%s is outside %s; the runner mutates only Sources/ of its repository' % (given, sources))
        if os.path.isdir(absolute):
            for folder, names, filenames in os.walk(absolute):
                names[:] = sorted(n for n in names if not os.path.islink(os.path.join(folder, n)))
                for name in sorted(filenames):
                    if name.endswith('.swift'):
                        path = os.path.join(folder, name)
                        if not inside(path, sources):
                            raise UsageError('%s resolves outside %s' % (os.path.relpath(path, root), sources))
                        files.append(os.path.relpath(path, root))
        elif absolute.endswith('.swift'):
            files.append(os.path.relpath(os.path.realpath(absolute), os.path.realpath(root)))
        else:
            raise UsageError('%s is not a Swift file or a folder' % given)
    seen, ordered = set(), []
    for rel in files:
        if rel not in seen:
            seen.add(rel)
            ordered.append(rel)
    return ordered


def target_of(rel):
    parts = rel.split('/')
    return parts[1] if len(parts) > 2 and parts[0] == 'Sources' else None


def read_lines(root, rel):
    with open(os.path.join(root, rel), 'rb') as handle:
        data = handle.read()
    return data, data.decode('utf-8').split('\n')


def plan(root, files, per_file, files_per_target, seed, operators, all_targets, named=frozenset()):
    """The sampled mutants: per target, up to `files_per_target` files with sites (all named files when files were
    named), and up to `per_file` mutants per file, the operators taken in turn in a seeded order. A file named on its
    own (`named`) is sampled also when a target or folder of it is: the draw over the target's files stays what it is
    without the name, and the named file joins the files it picks."""
    by_target = {}
    for rel in files:
        by_target.setdefault(target_of(rel), []).append(rel)
    mutants = []
    for target in sorted(by_target):
        candidates = []
        source = {}
        for rel in by_target[target]:
            data, lines = read_lines(root, rel)
            source[rel] = digest_of(data)
            found = [s for s in sites(lines) if s['operator'] in operators]
            if found:
                candidates.append((rel, found))
        if all_targets:
            rng = random.Random('%s:%s' % (seed, target))
            chosen = rng.sample(candidates, min(files_per_target, len(candidates)))
            chosen += [c for c in candidates if c[0] in named and c not in chosen]
            candidates = sorted(chosen, key=lambda c: c[0])
        for rel, found in candidates:
            rng = random.Random('%s:%s' % (seed, rel))
            groups = {}
            for site in found:
                groups.setdefault(site['operator'], []).append(site)
            order = sorted(groups)
            rng.shuffle(order)
            picked = []
            turn = 0
            while len(picked) < per_file and any(groups[op] for op in order):
                operator = order[turn % len(order)]
                turn += 1
                if not groups[operator]:
                    continue
                site = groups[operator].pop(rng.randrange(len(groups[operator])))
                picked.append(site)
            for site in sorted(picked, key=lambda s: (s['line'], s['operator'], s['after'])):
                mutants.append(dict(site, file=rel, target=target, source=source[rel]))
    return mutants


SUITE_ORDER = ['unit', 'integration', 'interop', 'calls', 'system', 'ui', 'locale']


def owning_tests(root, rel, temporary, cache={}):
    """The tests that own a Sources file, as (selection, notes): the selection is [(suite, pattern)] in the order
    `scripts/test.sh all` runs the suites, the notes say why a file has none. A target with its own `<Target>Tests`
    is owned by that target in the suite that runs it; any other file by what `scripts/affected.py --paths <file>`
    selects for a change of it (its JSON `suites`; a test target that only an opt-in suite runs is a note)."""
    target = target_of(rel)
    own = '%sTests' % target
    if os.path.isdir(os.path.join(root, 'Tests', own)) and own not in GATED:
        return [(SUITE_OF.get(own, 'unit'), '^(%s)\\.' % re.escape(own))], []
    key = (root, rel)
    if key not in cache:
        script = os.path.join(root, 'scripts', 'affected.py')
        if not os.path.isfile(script):
            cache[key] = ([], ['no test target of its own, and no scripts/affected.py to map it'])
            return cache[key]
        os.makedirs(temporary, exist_ok=True)
        run = subprocess.run([sys.executable, '-I', script, '--repo', root, '--paths', rel, '--format', 'json'],
                             cwd=root, capture_output=True, text=True, stdin=subprocess.DEVNULL,
                             env=dict(os.environ, TMPDIR=temporary + os.sep))
        if run.returncode != 0:
            raise RuntimeError('scripts/affected.py could not map %s: %s' % (rel, run.stderr.strip()))
        mapped = json.loads(run.stdout)
        if mapped.get('everything'):
            cache[key] = ([], ['scripts/affected.py maps it to every test; sample it with --test-command'])
            return cache[key]
        suites = mapped.get('suites') or {}
        selection = [(suite, suites[suite]) for suite in SUITE_ORDER if suites.get(suite)]
        notes = ['%s: %s' % (item['what'], item['reason']) for item in mapped.get('notRun') or []]
        if not selection and not notes:
            notes = ['scripts/affected.py selects no test for it']
        cache[key] = (selection, notes)
    return cache[key]


# ---------------------------------------------------------------------------------------------------------------
# The journal: originals saved before every change, restored after it or by the next run.

def digest_of(data):
    return hashlib.sha256(data).hexdigest()


def write_atomically(path, data, staging):
    """Replaces the file at `path` with `data` in one rename, so a kill leaves it whole, old or new: the bytes are
    written and synced in `staging` (on the same volume, outside Sources/), take the file's mode and replace it."""
    os.makedirs(staging, exist_ok=True)
    temporary = os.path.join(staging, 'replacement')
    with open(temporary, 'wb') as handle:
        handle.write(data)
        handle.flush()
        os.fsync(handle.fileno())
    if os.path.exists(path):
        os.chmod(temporary, os.stat(path).st_mode & 0o7777)
    os.replace(temporary, path)
    directory = os.open(os.path.dirname(path), os.O_RDONLY)
    try:
        os.fsync(directory)
    finally:
        os.close(directory)


class SignalsHeld:
    """Holds SIGINT, SIGTERM and SIGHUP while a file and its journal entry change together; a signal that arrives
    meanwhile is delivered once they agree."""
    HELD = {signal.SIGINT, signal.SIGTERM, signal.SIGHUP}

    def __enter__(self):
        self.before = signal.pthread_sigmask(signal.SIG_BLOCK, self.HELD)

    def __exit__(self, *problem):
        signal.pthread_sigmask(signal.SIG_SETMASK, self.before)
        return False


class Journal:
    """The originals of the files a mutant is in, each with the digest of that mutant: index.json maps a
    repository-relative path to { original, mutant } (digests), and the original's bytes are the file named by its
    digest."""

    def __init__(self, folder, root):
        self.folder = os.path.join(folder, 'journal')
        self.index = os.path.join(self.folder, 'index.json')
        self.root = root

    def entries(self):
        """The journal's entries; one a runner before the mutant digests wrote (a bare digest) has no mutant."""
        try:
            with open(self.index, encoding='utf-8') as handle:
                entries = json.load(handle)
        except FileNotFoundError:
            return {}
        return {rel: entry if isinstance(entry, dict) else {'original': entry, 'mutant': None}
                for rel, entry in entries.items()}

    def _write(self, entries):
        os.makedirs(self.folder, exist_ok=True)
        temporary = self.index + '.new'
        with open(temporary, 'w', encoding='utf-8') as handle:
            json.dump(entries, handle)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, self.index)
        directory = os.open(self.folder, os.O_RDONLY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)

    def save(self, rel, original, mutant):
        """Copies a file's bytes into the journal, with the digest of the mutant about to replace them, before the
        file changes."""
        os.makedirs(self.folder, exist_ok=True)
        digest = digest_of(original)
        copy = os.path.join(self.folder, digest)
        with open(copy, 'wb') as handle:
            handle.write(original)
            handle.flush()
            os.fsync(handle.fileno())
        entries = self.entries()
        entries[rel] = {'original': digest, 'mutant': digest_of(mutant)}
        self._write(entries)

    def _put_back(self, rel, entry):
        """Writes one journalled original back while its file holds the journalled mutant. Returns 'restored',
        'unchanged' when the file already holds its original (a run stopped before the mutant was written), or
        'refused' when it holds anything else or is gone: someone changed it since, and only they know which bytes
        to keep."""
        with open(os.path.join(self.folder, entry['original']), 'rb') as handle:
            data = handle.read()
        if digest_of(data) != entry['original']:
            raise RuntimeError('the journal copy of %s is damaged; restore it from git' % rel)
        target = os.path.join(self.root, rel)
        try:
            with open(target, 'rb') as handle:
                current = handle.read()
        except FileNotFoundError:
            return 'refused'
        if current == data:
            return 'unchanged'
        if entry.get('mutant') is None or digest_of(current) != entry['mutant']:
            return 'refused'
        write_atomically(target, data, os.path.join(os.path.dirname(self.folder), 'staging'))
        with open(target, 'rb') as handle:
            if handle.read() != data:
                raise RuntimeError('%s did not read back as it was' % rel)
        return 'restored'

    def put_back(self, rel):
        """Puts one file of the running mutant back and drops it from the journal; raises JournalConflict, leaving
        the file and its journal entry, when the file no longer holds the mutant."""
        with SignalsHeld():
            entry = self.entries().get(rel)
            if entry is None:
                raise RuntimeError('%s is not in the journal' % rel)
            if self._put_back(rel, entry) == 'refused':
                raise JournalConflict(self, [(rel, entry)])
            self.forget(rel)

    def restore(self):
        """Puts back every journalled file that still holds its mutant and empties the journal; returns the paths
        rewritten. A file that changed since is left as it is with its journal entry, and JournalConflict names it
        once the others are back."""
        with SignalsHeld():
            return self._restore()

    def _restore(self):
        entries = self.entries()
        restored, refused = [], []
        for rel, entry in sorted(entries.items()):
            outcome = self._put_back(rel, entry)
            if outcome == 'refused':
                refused.append((rel, entry))
            elif outcome == 'restored':
                restored.append(rel)
        if refused:
            kept = dict(refused)
            self._write(kept)
            needed = {entry['original'] for entry in kept.values()} | {'index.json'}
            for name in os.listdir(self.folder):
                if name not in needed:
                    os.remove(os.path.join(self.folder, name))
            raise JournalConflict(self, refused, restored)
        for name in os.listdir(self.folder) if os.path.isdir(self.folder) else []:
            os.remove(os.path.join(self.folder, name))
        return restored

    def forget(self, rel):
        """Drops a file from the journal once it is back; an empty journal leaves no index behind."""
        entries = self.entries()
        entry = entries.pop(rel, None)
        if entries:
            self._write(entries)
        else:
            try:
                os.remove(self.index)
            except FileNotFoundError:
                pass
        if entry and entry['original'] not in {other['original'] for other in entries.values()}:
            try:
                os.remove(os.path.join(self.folder, entry['original']))
            except FileNotFoundError:
                pass


# ---------------------------------------------------------------------------------------------------------------
# Running.

class Runner:
    def __init__(self, root, options):
        self.root = root
        self.options = options
        self.work = os.path.join(root, '.build', 'mutate')
        self.temporary = os.path.join(self.work, 'tmp')
        self.journal = Journal(self.work, root)
        self.child = None

    def owners(self, mutant):
        """The mutant's test selection and notes (owning_tests); none is computed for a given test command."""
        if self.options.test_command is not None:
            return [], []
        return owning_tests(self.root, mutant['file'], self.temporary)

    def environment(self, mutant, selection):
        env = dict(os.environ)
        os.makedirs(self.temporary, exist_ok=True)
        env.update({
            'TMPDIR': self.temporary + os.sep,
            'MUTATE_ROOT': self.root,
            'MUTATE_RUNNER_PID': str(os.getpid()),
            'MUTATE_FILE': mutant['file'] if mutant else '',
            'MUTATE_TARGET': mutant['target'] if mutant else '',
            'MUTATE_SELECTION': ' '.join('%s:%s' % pair for pair in selection),
        })
        return env

    def command(self, kind, selection):
        """The build command, or the test command of a selection: `swift test --filter` for a `unit` pattern, and
        `scripts/test.sh <suite> -- --filter <pattern>` for the other suites, whose servers, peers and environment
        the runner script sets up; the commands of several suites run one after another while they pass."""
        given = self.options.build_command if kind == 'build' else self.options.test_command
        if given is not None:
            return given
        flags = '--cache-path %s' % shlex.quote(os.path.join(self.root, '.tools', 'swiftpm-cache'))
        scratch = ''
        if self.options.scratch_path:
            scratch = os.path.join(self.root, self.options.scratch_path)
            flags += ' --scratch-path %s' % shlex.quote(scratch)
        if kind == 'build':
            return 'swift build --build-tests %s' % flags
        calls = []
        for suite, pattern in selection:
            if suite == 'unit':
                calls.append('swift test --skip-build %s --filter %s' % (flags, shlex.quote(pattern)))
            else:
                calls.append('/bin/bash %s %s%s -- --filter %s' % (
                    shlex.quote(os.path.join(self.root, 'scripts', 'test.sh')), suite,
                    ' --scratch-path %s' % shlex.quote(scratch) if scratch else '', shlex.quote(pattern)))
        return ' && '.join(calls)

    def run(self, kind, mutant, selection, timeout):
        """Runs the build or test command in its own process group; returns 'passed', 'failed' or 'timeout'."""
        log = os.path.join(self.work, 'last-%s.log' % kind)
        with open(log, 'wb') as output:
            self.child = subprocess.Popen(self.command(kind, selection), shell=True, cwd=self.root, stdout=output,
                                          stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                          env=self.environment(mutant, selection), start_new_session=True)
            try:
                status = self.child.wait(timeout=timeout)
            except subprocess.TimeoutExpired:
                self.stop_child()
                return 'timeout'
            except BaseException:
                self.stop_child()
                raise
            finally:
                self.child = None
        return 'passed' if status == 0 else 'failed'

    def stop_child(self):
        child = self.child
        if child and child.poll() is None:
            try:
                os.killpg(child.pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
            child.wait()

    def apply(self, mutant):
        """Journals the file with the mutant's digest, then writes the mutant."""
        data, lines = read_lines(self.root, mutant['file'])
        if digest_of(data) != mutant['source']:
            raise RuntimeError('%s changed after the run sampled its mutants' % mutant['file'])
        changed = list(lines)
        for index, text in mutant['edits']:
            changed[index] = text
        mutated = '\n'.join(changed).encode('utf-8')
        with SignalsHeld():
            self.journal.save(mutant['file'], data, mutated)
            write_atomically(os.path.join(self.root, mutant['file']), mutated, os.path.join(self.work, 'staging'))

    def put_back(self, mutant):
        self.journal.put_back(mutant['file'])


def describe(mutant):
    before = mutant['before'] if len(mutant['before']) <= 90 else mutant['before'][:87] + '...'
    after = mutant['after'] if len(mutant['after']) <= 90 else mutant['after'][:87] + '...'
    if mutant['after'] == '':
        return '%s:%d: %s: `%s` removed' % (mutant['file'], mutant['line'], mutant['operator'], before)
    return '%s:%d: %s: `%s` -> `%s`' % (mutant['file'], mutant['line'], mutant['operator'], before, after)


def say(text):
    sys.stderr.write('mutate: %s\n' % text)
    sys.stderr.flush()


def parse(argv):
    parser = argparse.ArgumentParser(prog='scripts/mutate.sh', add_help=True, description='Breakage runner (PLAN W15.1).')
    parser.add_argument('paths', nargs='*', help='Sources files or folders to sample')
    parser.add_argument('--all-targets', action='store_true', help='sample every target under Sources/')
    parser.add_argument('--target', action='append', default=[], help='a Sources target to sample (repeatable)')
    parser.add_argument('--files-per-target', type=int, default=2)
    parser.add_argument('--per-file', type=int, default=1)
    parser.add_argument('--seed', default='1')
    parser.add_argument('--operators', default=','.join(OPERATORS))
    parser.add_argument('--list', action='store_true', help='print the sampled mutants; change nothing')
    parser.add_argument('--build-command')
    parser.add_argument('--test-command')
    parser.add_argument('--scratch-path')
    parser.add_argument('--timeout', type=int, default=1800)
    parser.add_argument('--no-baseline', action='store_true')
    parser.add_argument('--report')
    parser.add_argument('--restore', action='store_true')
    parser.add_argument('--root')
    try:
        options = parser.parse_args(argv)
    except SystemExit as stop:
        if stop.code in (0, None):
            raise
        raise UsageError('bad arguments (see --help)')
    operators = [o for o in options.operators.split(',') if o]
    unknown = [o for o in operators if o not in OPERATORS]
    if unknown:
        raise UsageError('unknown operator %s; operators: %s' % (', '.join(unknown), ', '.join(OPERATORS)))
    options.operator_list = operators
    if options.per_file < 1 or options.files_per_target < 1 or options.timeout < 1:
        raise UsageError('--per-file, --files-per-target and --timeout take a whole number of at least 1')
    return options


def main(argv):
    options = parse(argv)
    root = os.path.realpath(options.root or os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
    if not os.path.isdir(os.path.join(root, 'Sources')):
        raise UsageError('%s holds no Sources/ folder' % root)
    runner = Runner(root, options)
    if options.report and not inside(os.path.join(root, options.report) if not os.path.isabs(options.report) else options.report, root):
        raise UsageError('the report %s is outside the repository %s' % (options.report, root))
    if options.scratch_path and not inside(options.scratch_path if os.path.isabs(options.scratch_path) else os.path.join(root, options.scratch_path), root):
        raise UsageError('the build folder %s is outside the repository %s' % (options.scratch_path, root))

    # Folders first, then the files named on their own: a target's draw is over its files in the folder's order,
    # whether or not one of them is also named.
    is_folder = lambda p: os.path.isdir(p if os.path.isabs(p) else os.path.join(root, p))
    inputs = [p for p in options.paths if is_folder(p)]
    inputs += [os.path.join('Sources', t) for t in options.target]
    if options.all_targets:
        inputs += [os.path.join('Sources', t) for t in sorted(os.listdir(os.path.join(root, 'Sources')))
                   if os.path.isdir(os.path.join(root, 'Sources', t))]
    named_paths = [p for p in options.paths if not is_folder(p)]
    files = resolve_inputs(root, inputs + named_paths)
    named = set(resolve_inputs(root, named_paths))
    if not files and not options.restore:
        raise UsageError('name Sources files or folders, --target or --all-targets')

    os.makedirs(runner.work, exist_ok=True)
    lock = open(os.path.join(runner.work, 'run.lock'), 'w')
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        raise UsageError('another mutation run holds %s' % os.path.join(runner.work, 'run.lock'))

    def interrupt(number, frame):
        raise Interrupted(number)

    for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(number, interrupt)

    if options.list:
        # --list changes nothing, so it never puts a journalled original back either.
        pending = runner.journal.entries()
        if pending:
            raise JournalError('the journal holds %s, which a stopped run left with a mutant in it; --list changes '
                               'nothing, so run --restore first' % ', '.join(sorted(pending)))
        for mutant in plan(root, files, options.per_file, options.files_per_target, options.seed,
                           options.operator_list, sampled(root, options), named):
            print(describe(mutant))
        return 0

    restore_journal(runner, 'restored %s, which a killed run left changed')
    if options.restore:
        return 0

    mutants = plan(root, files, options.per_file, options.files_per_target, options.seed, options.operator_list,
                   sampled(root, options), named)
    say('%d mutants in %d files of %d targets (seed %s)' % (len(mutants), len({m['file'] for m in mutants}),
                                                            len({m['target'] for m in mutants}), options.seed))
    results = []
    baselines = {}
    status = 0
    try:
        # The baselines first: one build of the unmutated tree, then each selection's tests once, which also sets
        # the time limit of the mutant runs of that selection.
        owners = {m['file']: runner.owners(m) for m in mutants}
        first_of = {}
        for mutant in mutants:
            selection = tuple(owners[mutant['file']][0])
            if selection or options.test_command is not None:
                first_of.setdefault((mutant['target'], selection), mutant)
        if options.no_baseline:
            baselines = {key: (True, options.timeout) for key in first_of}
        elif first_of:
            built = runner.run('build', next(iter(first_of.values())), [], options.timeout)
            for key, mutant in first_of.items():
                selection = key[1]
                started = time.monotonic()
                tested = runner.run('test', mutant, selection, options.timeout) if built == 'passed' else 'skipped'
                took = time.monotonic() - started
                good = built == 'passed' and tested == 'passed'
                baselines[key] = (good, min(options.timeout, max(120, int(took * 3) + 60)))
                say('%s: baseline %s (build %s, tests %s in %d s)' % (mutant['target'], 'passed' if good else 'FAILED',
                                                                      built, tested, took))
                if not good:
                    kept = os.path.join(runner.work, 'baseline-%s.log' % mutant['target'])
                    os.replace(os.path.join(runner.work, 'last-%s.log' % ('test' if built == 'passed' else 'build')), kept)
                    say('%s: its log is %s' % (mutant['target'], os.path.relpath(kept, root)))
        for number, mutant in enumerate(mutants, 1):
            selection, notes = owners[mutant['file']]
            selection = tuple(selection)
            key = (mutant['target'], selection)
            if key not in baselines:
                note = '; '.join(notes) or 'no owning tests'
                results.append(dict(mutant, outcome='no-tests', seconds=0, note=note))
                say('[%d/%d] %s: not run: %s' % (number, len(mutants), describe(mutant), note))
                continue
            good, timeout = baselines[key]
            if not good:
                results.append(dict(mutant, outcome='baseline-failed', seconds=0))
                status = max(status, EXIT_BASELINE)
                continue
            started = time.monotonic()
            runner.apply(mutant)
            try:
                built = runner.run('build', mutant, selection, options.timeout)
                if built != 'passed':
                    outcome = 'not-viable'
                else:
                    tested = runner.run('test', mutant, selection, timeout)
                    outcome = {'passed': 'survived', 'failed': 'killed', 'timeout': 'hang'}[tested]
            finally:
                runner.stop_child()
                runner.put_back(mutant)
            results.append(dict(mutant, outcome=outcome, seconds=int(time.monotonic() - started),
                                selection=['%s:%s' % pair for pair in selection]))
            say('[%d/%d] %s: %s' % (number, len(mutants), describe(mutant), outcome))
    except Interrupted as stop:
        runner.stop_child()
        restore_journal(runner, 'restored %s')
        say('stopped by signal %d' % stop.number)
        return 128 + stop.number
    except Exception:
        runner.stop_child()
        restore_journal(runner, 'restored %s')
        raise
    finally:
        runner.stop_child()

    survivors = [r for r in results if r['outcome'] == 'survived']
    report_path = options.report or os.path.join(runner.work, 'report.json')
    if not os.path.isabs(report_path):
        report_path = os.path.join(root, report_path)
    os.makedirs(os.path.dirname(report_path), exist_ok=True)
    with open(report_path, 'w', encoding='utf-8') as handle:
        json.dump({'seed': options.seed, 'perFile': options.per_file, 'filesPerTarget': options.files_per_target,
                   'mutants': [{k: v for k, v in r.items() if k not in ('edits', 'source')} for r in results]}, handle,
                  indent=1)
    print('survivors:')
    for survivor in survivors:
        print(describe(survivor))
    print('summary:')
    print('| Target | Mutants | Killed | Survived | Not viable | Hangs | Not run |')
    print('|--------|---------|--------|----------|------------|-------|---------|')
    for target in sorted({r['target'] for r in results}):
        rows = [r for r in results if r['target'] == target]
        count = lambda kind: sum(1 for r in rows if r['outcome'] == kind)
        print('| %s | %d | %d | %d | %d | %d | %d |' % (target, len(rows), count('killed'), count('survived'), count('not-viable'),
                                                    count('hang'), count('no-tests') + count('baseline-failed')))
    if survivors:
        status = max(status, EXIT_SURVIVORS) if status != EXIT_BASELINE else status
    return status


def sampled(root, options):
    """Whether the run samples files per target (targets or folders named) rather than taking every named file."""
    return options.all_targets or bool(options.target) or any(os.path.isdir(os.path.join(root, p)) for p in options.paths)


def restore_journal(runner, message):
    """Puts back what the journal holds (Journal.restore), saying so for each file rewritten, also when a file it
    must leave stops it."""
    try:
        restored = runner.journal.restore()
    except JournalConflict as conflict:
        for rel in conflict.restored:
            say(message % rel)
        raise
    for rel in restored:
        say(message % rel)


if __name__ == '__main__':
    try:
        sys.exit(main(sys.argv[1:]))
    except UsageError as problem:
        sys.stderr.write('mutate: %s\n' % problem)
        sys.exit(EXIT_USAGE)
    except JournalError as problem:
        sys.stderr.write('mutate: %s\n' % problem)
        sys.exit(EXIT_JOURNAL)
    except Interrupted as stop:
        sys.exit(128 + stop.number)
    except Exception as problem:  # an internal error never reads as a run without survivors
        sys.stderr.write('mutate: internal error: %s: %s\n' % (type(problem).__name__, problem))
        sys.exit(EXIT_INTERNAL)
