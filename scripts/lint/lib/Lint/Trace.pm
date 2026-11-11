# The trace table of PLAN W15.1 (docs/TRACE.md) as lint rule L43 reads it: the requirement ids the design documents
# define, the tests the test targets declare with the suite that runs each, and the rows of the table.
#
# A requirement id comes from one of the sources in @SOURCES: a numbered or bulleted item of a section of
# docs/REQUIREMENTS.md, the first cell of a table row of a named section of an architecture document, the ordinal of a
# table row of a section whose rows carry no id (a budget, a domain report's mode), a test the design names in a
# section's text, a cell of a plan table, or an operation of the checked-in spec manifest. A source whose document is missing from the checked root
# gives no ids (a fixture root holds only the documents its case needs); a document that is present but lacks the
# section a source names is an error, so a renamed heading never empties the trace silently.
#
# A test is an `@Test` function of a Swift file under Tests/ (Fixtures/ excluded by the engine's walk). Its reference in
# the table is `Target/function` or, when the name is not unique in the target, `Target/Suite/function`, where Target
# is the folder under Tests/ and Suite the innermost type around the function. A test that no default suite of
# scripts/test.sh runs carries its gate after the reference: `Target/function` (platform).
package Lint::Trace;

use strict;
use warnings;
use Lint::Views;
use JSON::PP ();
use B ();

# The trace table, relative to the checked root.
our $TRACE = 'docs/TRACE.md';

# The header of every table of docs/TRACE.md whose rows are trace rows; other tables (the survivor table, the
# legend) are text.
our $HEADER = '| Row | Requirement | Tests | Gap |';

# The documents the requirements come from, by the short names @SOURCES uses.
my %DOC = (
    req => 'docs/REQUIREMENTS.md',
    arch => 'docs/ARCHITECTURE.md',
    plan => 'docs/PLAN.md',
    bb => 'docs/architecture/00-backbone.md',
    pn => 'docs/architecture/10-process-and-notifications.md',
    dc => 'docs/architecture/20-data-core.md',
    ei => 'docs/architecture/30-e2ee-and-identity.md',
    es => 'docs/architecture/40-edge-and-surface.md',
    aa => 'docs/architecture/50-agent-access.md',
);

# The spec manifest the operations of PLAN 2.1 and 2.3 come from (scripts/gen-endpoints.rb writes it).
our $MANIFEST = 'Tests/Fixtures/spec/manifest.json';

# The requirement sources, in the order docs/TRACE.md lists their sections. Kinds:
# - list: the top-level items (`1. ` or `- ` at the start of a line) of the section under `heading`, up to the next
#   heading of any level; the id is `prefix` and the item's ordinal.
# - table: every table row of the section under `heading` (up to the next heading of the same or a higher level)
#   whose first cell matches `first`; the id is `prefix` and the first capture. With `group`, a first cell that is
#   only a list of ids (`MP1 to MP9, MP11`, `V7, V8, V9`) gives one requirement per id, each with the row's cells.
# - cells: every cell of those rows that matches `cell`; the id is `prefix` and the first capture.
# - rows: every table row of the section but header rows (a row the separator line follows); the id is `prefix` and
#   the row's ordinal in the section. With `table`, only the rows of the section's tables whose first header cell is
#   that text (BB 9.1 holds the laws, then the budgets), numbered within them; a section without such a table is an
#   error, as a missing section is.
# - names: every test the section names in backticks (a lowerCamel name of at least 12 characters, or a suite whose
#   name ends in Tests), once each; the id is `prefix` and the name.
# A subsystem's own ids carry its document's prefix (DC-, EI-, PN-, ES-) so they never repeat another document's: the
# subsystem law tables give `<DOC>-LAW-<n>` beside ARCHITECTURE.md's `LAW-<n>`. PN 1.15's budget rows are `PN-BUD<n>`,
# because PLAN 0 gives `PN-B1` to `PN-B27` to PN's backbone issues, which code cites; BB 9.1's budget table, the single
# source of every budget, gives `BB-BUD<n>` (`BB-B<n>` are BB 0.1's design rules), and DC 10.6's queries, whose rows
# carry their own targets and gating counts, `DC-Q<n>`. PLAN 3's failure modes keep their bare
# `C<n>`; DESIGN.md numbers its shared components with C as well (C28 to C70; revision 2's C1 to C27 are retired), so
# its rows (section 13 of docs/TRACE.md, after W14.15) will be `DS-C<n>`, never `C<n>`.
our @SOURCES = (
    { doc => 'req', kind => 'list', heading => qr/^## Owner's requirements\b/, prefix => 'REQ-OWN-' },
    { doc => 'req', kind => 'list', heading => qr/^## Notifications\s*$/, prefix => 'REQ-NOTIFY-' },
    { doc => 'req', kind => 'list', heading => qr/^## Owner decisions\s*$/, prefix => 'REQ-DECISION-' },
    { doc => 'req', kind => 'list', heading => qr/^## Agent access\s*$/, prefix => 'REQ-AGENT-' },
    { doc => 'req', kind => 'list', heading => qr/^## How research on other clients is used\s*$/, prefix => 'REQ-RESEARCH-' },
    { doc => 'req', kind => 'list', heading => qr/^## Logging\s*$/, prefix => 'REQ-LOG-' },
    { doc => 'req', kind => 'list', heading => qr/^## Hard rules\s*$/, prefix => 'REQ-HARD-' },
    { doc => 'req', kind => 'list', heading => qr/^## Test rules\b/, prefix => 'REQ-TEST-' },
    { doc => 'arch', kind => 'table', heading => qr/^### 4\.1 Laws\s*$/, first => qr/^(\d+) /, prefix => 'LAW-' },
    { doc => 'plan', kind => 'cells', heading => qr/^## 3\. Failure-mode regression tests\b/, cell => qr/^(C\d+)$/, prefix => '' },
    { doc => 'bb', kind => 'table', heading => qr/^### 0\.1 Design rules\s*$/, first => qr/^(B\d+)\./, prefix => 'BB-' },
    { doc => 'bb', kind => 'table', heading => qr/^### 1\.2 Graph rules\s*$/, first => qr/^(G\d+)$/, prefix => 'BB-' },
    { doc => 'bb', kind => 'table', heading => qr/^### 1\.7 Lint rules\s*$/, first => qr/^(L\d+) /, prefix => 'BB-' },
    { doc => 'bb', kind => 'rows', heading => qr/^### 9\.1 The 24 laws\s*$/, table => 'Budget', prefix => 'BB-BUD' },
    { doc => 'bb', kind => 'table', heading => qr/^## 11\. Backbone acceptance tests\s*$/, first => qr/^(BB-A\d+[a-z]?)$/, prefix => '' },
    { doc => 'pn', kind => 'table', heading => qr/^### 0\.1 The decisions in one table\s*$/, first => qr/^(PN-D\d+)$/, prefix => '' },
    { doc => 'pn', kind => 'table', heading => qr/^### 4\.2 Tests\s*$/, first => qr/^(PN-[TSPM]\d+[a-z]?)$/, prefix => '' },
    { doc => 'pn', kind => 'rows', heading => qr/^### 1\.15 Budgets and agent resource limits\s*$/, prefix => 'PN-BUD' },
    { doc => 'pn', kind => 'table', heading => qr/^### 2\.2 Laws\s*$/, first => qr/^(\d+)\b/, prefix => 'PN-LAW-' },
    { doc => 'pn', kind => 'table', heading => qr/^### 2\.3 Major modes of the domain reports\s*$/, first => qr/^([A-Z][A-Z0-9]*(?:-\d+|\d+))\b/, prefix => 'PN-', group => 1 },
    { doc => 'dc', kind => 'rows', heading => qr/^## 17\. Performance budgets\s*$/, prefix => 'DC-B' },
    { doc => 'dc', kind => 'rows', heading => qr/^### 10\.6 Queries\s*$/, prefix => 'DC-Q' },
    { doc => 'dc', kind => 'table', heading => qr/^### 18\.2 Laws\s*$/, first => qr/^(\d+)\b/, prefix => 'DC-LAW-' },
    { doc => 'dc', kind => 'rows', heading => qr/^### 18\.3 Major modes of DC's domains\s*$/, prefix => 'DC-M' },
    { doc => 'dc', kind => 'names', heading => qr/^### 20\.4 Property and model tests\s*$/, prefix => 'DC-PROP-' },
    { doc => 'dc', kind => 'names', heading => qr/^### 20\.5 Static checks\s*$/, prefix => 'DC-STATIC-' },
    { doc => 'ei', kind => 'table', heading => qr/^### 1\.2 Ground rules for this subsystem\s*$/, first => qr/^(E\d+) /, prefix => 'EI-' },
    { doc => 'ei', kind => 'rows', heading => qr/^### 1\.33 Performance budgets\s*$/, prefix => 'EI-B' },
    { doc => 'ei', kind => 'table', heading => qr/^### 2\.1 Laws\s*$/, first => qr/^(\d+)\b/, prefix => 'EI-LAW-' },
    { doc => 'ei', kind => 'rows', heading => qr/^### 2\.3 Major failure modes of EI's domains\s*$/, prefix => 'EI-M' },
    { doc => 'es', kind => 'table', heading => qr/^### 1\.10 Performance budgets\b/, first => qr/^(ES-B\d+[a-z]?)(?:\s+\([^()]*\))?$/, prefix => '' },
    { doc => 'es', kind => 'table', heading => qr/^### 2\.2 Laws in scope\s*$/, first => qr/^(\d+)\b/, prefix => 'ES-LAW-' },
    { doc => 'es', kind => 'table', heading => qr/^### 2\.3 Major modes of the ES domains\s*$/, first => qr/^([A-Z][A-Z0-9]*(?:-\d+|\d+))\b/, prefix => 'ES-' },
    { doc => 'es', kind => 'table', heading => qr/^### 4\.3 Bundle and GUI acceptance\b/, first => qr/^(ES-S\d+[a-z]?)$/, prefix => '' },
    { doc => 'aa', kind => 'table', heading => qr/^### 0\.1 The decisions in one table\s*$/, first => qr/^(AA-D\d+)$/, prefix => '' },
    { doc => 'aa', kind => 'table', heading => qr/^### 0\.4 Platform probes\b/, first => qr/^(AA-P\d+[a-z]?)$/, prefix => '' },
    { doc => 'aa', kind => 'table', heading => qr/^## 14\. Budgets\s*$/, first => qr/^(AA-B\d+[a-z]?)$/, prefix => '' },
    { doc => 'aa', kind => 'table', heading => qr/^### 17\.5 The generic tests\s*$/, first => qr/^(AA-G\d+[a-z]?)$/, prefix => '' },
    { doc => 'aa', kind => 'table', heading => qr/^## 18\. Test catalogue\s*$/, first => qr/^(AA-[A-Z]+\d+[a-z]?)$/, prefix => '' },
    { doc => 'aa', kind => 'table', heading => qr/^### 20\.1 Lint rules\s*$/, first => qr/^(AA-L\d+) /, prefix => '' },
    { doc => 'plan', kind => 'cells', heading => qr/^### 2\.2 Modules\b/, cell => qr/^`([a-z0-9_]+)\.md`$/, prefix => 'MOD-' },
);

# Rows the trace table defines itself, with no source document: the user-visible capabilities of PLAN W15.2, each the
# work item of one capability test.
our $OWN_ROWS = qr/^CAP-[a-z0-9-]+$/;

# A table's separator line, `|---|:--:|`.
my $SEPARATOR = qr/^\s*\|[\s:|-]+$/;

# One id of a grouped first cell: letters and digits ending in a number, the number after a dash or not (`MP11`,
# `DESKTOP-01`).
my $GROUP_ITEM = qr/[A-Z][A-Z0-9]*?-?\d+/;

# The header of a table column that holds a row's tests (a budget's "Protected by (gating count)", a rule's "Enforced
# by", ES 4.3's "Check").
our $TEST_COLUMN = qr/^(?:Tests?|Regression tests?|Protected by\b.*|Enforced by|Check)$/;

# What a budget's test column says when the design still owes the count test that gates it ("*Report only* until a
# count test lands", "which no test pins yet", "not yet gated"), or the package that owes it ("(owed by run-17
# S-CALLS)": PN 1.15 and ES 1.10 name the package until its test lands, CR-W13-99).
our $OWED = qr/until a count test|no test pins|not yet gated|no gating test\b[^.;]*\byet\b|\bowed by [^);]*[^);\s]/i;

# The ids of trace rows: what a first cell of a trace table must look like.
my $ROW_ID = qr/^[A-Z][A-Za-z0-9]*(?:[-.][A-Za-z0-9_]+)*$/;

# read_lines($root, $rel): the file's lines without their newlines, or undef when it cannot be read.
sub read_lines {
    my ($root, $rel) = @_;
    my $text = Lint::slurp("$root/$rel");
    return undef unless defined $text;
    my @lines = split /\n/, $text, -1;
    pop @lines if @lines && $lines[-1] eq '';
    return \@lines;
}

# split_cells($line): the trimmed cells of a Markdown table row; a `|` inside backticks belongs to its cell.
sub split_cells {
    my ($line) = @_;
    my @cells;
    my ($cell, $ticks) = ('', 0);
    my $body = $line;
    $body =~ s/^\s*\|//;
    for my $char (split //, $body) {
        if ($char eq '`') { $ticks = !$ticks; $cell .= $char; next }
        if ($char eq '|' && !$ticks) { push @cells, $cell; $cell = ''; next }
        $cell .= $char;
    }
    push @cells, $cell if $cell =~ /\S/;
    s/^\s+|\s+$//g for @cells;
    return @cells;
}

# group_ids($cell): the ids of a first cell that is only a list of ids, ranges expanded (`MP1 to MP9, MP11` gives MP1
# to MP9 and MP11; a number keeps its width, `DESKTOP-01 to DESKTOP-03`), or an empty list for any other cell.
sub group_ids {
    my ($cell) = @_;
    my $part = qr/$GROUP_ITEM(?:\s+to\s+$GROUP_ITEM)?/;
    return () unless $cell =~ /^$part(?:\s*,\s*$part)*$/ && $cell =~ /,|\sto\s/;
    my @ids;
    for my $item (split /\s*,\s*/, $cell) {
        if ($item =~ /^([A-Z][A-Z0-9]*?-?)(\d+)\s+to\s+([A-Z][A-Z0-9]*?-?)(\d+)$/) {
            my ($stem, $from, $other, $to) = ($1, $2, $3, $4);
            return () if $stem ne $other || $to <= $from;
            push @ids, map { $stem . sprintf('%0*d', length $from, $_) } $from .. $to;
            next;
        }
        push @ids, $item;
    }
    return @ids;
}

# header($lines, $index, $start): the cells of the header row of the table that holds line $index, a table that starts
# after line $start.
sub header {
    my ($lines, $index, $start) = @_;
    my $top = $index;
    $top-- while $top - 1 > $start && $lines->[$top - 1] =~ /^\s*\|/;
    return [split_cells($lines->[$top])];
}

# owed_count($requirement): the words of a requirement's test column that say its design still owes the count test
# that gates it, or undef.
sub owed_count {
    my ($requirement) = @_;
    my ($cells, $header) = ($requirement->{cells} || [], $requirement->{header} || []);
    for my $k (0 .. $#$header) {
        next unless $header->[$k] =~ $TEST_COLUMN && defined $cells->[$k];
        return $1 if $cells->[$k] =~ /($OWED)/;
    }
    return undef;
}

# section($lines, $heading, $any): the first and last index (0-based, inclusive) of the lines under the first heading
# that matches, up to the next heading of the same or a higher level (any level with $any), or an empty list when no
# heading matches.
sub section {
    my ($lines, $heading, $any) = @_;
    for my $start (0 .. $#$lines) {
        next unless $lines->[$start] =~ $heading;
        my ($hashes) = $lines->[$start] =~ /^(#+)/;
        my $level = length($hashes // '#');
        my $end = $#$lines;
        for my $next ($start + 1 .. $#$lines) {
            next unless $lines->[$next] =~ /^(#+)\s/;
            next if !$any && length($1) > $level;
            $end = $next - 1;
            last;
        }
        return ($start, $end);
    }
    return ();
}

# requirements($root): every requirement id of the checked root's documents, as
# ({ id, path, line, text, cells, header, group }, ...), and the errors of the sources whose section is missing, as
# ({ path, line, message }, ...). `cells` holds a table row's cells, `header` its table's header cells, `text` the item
# or the row; `group` lists the ids of a grouped first cell (without the prefix).
sub requirements {
    my ($root) = @_;
    my (@found, @errors, %lines);
    for my $source (@SOURCES) {
        my $rel = $DOC{ $source->{doc} };
        $lines{$rel} //= read_lines($root, $rel) // 0;
        my $lines = $lines{$rel};
        next unless $lines;
        my @range = section($lines, $source->{heading}, $source->{kind} eq 'list');
        if (!@range) {
            push @errors, { path => $rel, line => 1,
                message => "no section matches $source->{heading} ($source->{prefix}...); L43 cannot read those requirements" };
            next;
        }
        my ($start, $end) = @range;
        if ($source->{kind} eq 'names') {
            my %seen;
            for my $index ($start + 1 .. $end) {
                while ($lines->[$index] =~ /`([a-z][A-Za-z0-9]{11,}|[A-Z][A-Za-z0-9]*Tests)`/g) {
                    next if $seen{$1}++;
                    push @found, { id => "$source->{prefix}$1", path => $rel, line => $index + 1, text => $1, cells => [] };
                }
            }
            next;
        }
        if ($source->{kind} eq 'list') {
            my ($ordinal, $current) = (0, undef);
            for my $index ($start + 1 .. $end) {
                my $line = $lines->[$index];
                if ($line =~ /^(?:\d+\.|-)\s+(.*)$/) {
                    $ordinal++;
                    $current = { id => "$source->{prefix}$ordinal", path => $rel, line => $index + 1, text => $1, cells => [] };
                    push @found, $current;
                } elsif ($current && $line =~ /^\s+(\S.*)$/) {
                    $current->{text} .= " $1";
                } elsif ($line !~ /\S/) {
                    next;
                } else {
                    $current = undef;
                }
            }
            next;
        }
        my ($ordinal, $tables) = (0, 0);
        for my $index ($start + 1 .. $end) {
            my $line = $lines->[$index];
            next unless $line =~ /^\s*\|/;
            my @cells = split_cells($line);
            next unless @cells;
            if ($source->{kind} eq 'rows') {
                next if $line =~ $SEPARATOR;
                if ($index < $end && $lines->[$index + 1] =~ $SEPARATOR) {
                    $tables++ if !$source->{table} || $cells[0] eq $source->{table};
                    next;
                }
                my $header = header($lines, $index, $start);
                next if $source->{table} && ($header->[0] // '') ne $source->{table};
                $ordinal++;
                push @found, { id => "$source->{prefix}$ordinal", path => $rel, line => $index + 1, text => join(' | ', @cells),
                    cells => \@cells, header => $header };
                next;
            }
            if ($source->{kind} eq 'table') {
                my @ids = $source->{group} ? group_ids($cells[0]) : ();
                @ids = ($1) if !@ids && $cells[0] =~ $source->{first};
                next unless @ids;
                my $header = header($lines, $index, $start);
                for my $id (@ids) {
                    push @found, { id => "$source->{prefix}$id", path => $rel, line => $index + 1, text => join(' | ', @cells),
                        cells => \@cells, header => $header, (@ids > 1 ? (group => \@ids) : ()) };
                }
                next;
            }
            for my $cell (@cells) {
                next unless $cell =~ $source->{cell};
                push @found, { id => "$source->{prefix}$1", path => $rel, line => $index + 1, text => $cell, cells => \@cells };
            }
        }
        if ($source->{table} && !$tables) {
            push @errors, { path => $rel, line => $start + 1,
                message => "no table of the section has a first column headed \"$source->{table}\" ($source->{prefix}...); L43 cannot read those requirements" };
        }
    }
    push @found, operations($root);
    return (\@found, \@errors);
}

# operations($root): the operations of the spec manifest, client-server ones as `OP-<operationId>` and Identity
# Service ones as `OP-identity-<operationId>`, each at the line of its operationId; none without the manifest.
sub operations {
    my ($root) = @_;
    my $lines = read_lines($root, $MANIFEST);
    return () unless $lines;
    my (@found, $identity);
    for my $index (0 .. $#$lines) {
        my $line = $lines->[$index];
        $identity = 0 if $line =~ /^\s*"operations"\s*:/;
        $identity = 1 if $line =~ /^\s*"identityOperations"\s*:/;
        next unless $line =~ /^\s*"operationId"\s*:\s*"([^"]+)"/;
        my $id = ($identity ? 'OP-identity-' : 'OP-') . $1;
        push @found, { id => $id, path => $MANIFEST, line => $index + 1, text => $1, cells => [] };
    }
    return @found;
}

# trace_rows($root): the rows of every trace table of docs/TRACE.md (tables under $HEADER), as
# ({ id, line, requirement, tests, gap, cells }, ...), and the line of the section that holds the redesigned
# interface's rows (or undef); an empty list without the file.
sub trace_rows {
    my ($root) = @_;
    my $lines = read_lines($root, $TRACE);
    return () unless $lines;
    my (@rows, $in_table);
    for my $index (0 .. $#$lines) {
        my $line = $lines->[$index];
        if ($line !~ /^\s*\|/) { $in_table = 0; next }
        my $normal = join(' ', split ' ', $line);
        if ($normal eq $HEADER) { $in_table = 1; next }
        next unless $in_table;
        next if $line =~ /^\s*\|[\s:|-]+$/;
        my @cells = split_cells($line);
        push @rows, { id => $cells[0] // '', line => $index + 1, requirement => $cells[1] // '', tests => $cells[2] // '',
            gap => $cells[3] // '', cells => \@cells };
    }
    return \@rows;
}

# row_id_ok($id): whether a first cell has the shape of a row id.
sub row_id_ok { return $_[0] =~ $ROW_ID ? 1 : 0 }

# tests_cell($cell): what a Tests cell says, as { kind => 'refs', refs => [{ ref, gate }...], rest } (rest is the
# text left once the references and their separators are removed), { kind => 'na', reason }, or { kind => 'none' }.
sub tests_cell {
    my ($cell) = @_;
    return { kind => 'na', reason => $1 } if $cell =~ /^n\/a:\s*(.*)$/;
    return { kind => 'none' } if $cell eq 'none' || $cell eq '';
    my (@refs, $rest);
    $rest = $cell;
    while ($cell =~ /`([^`]+)`(?:\s*\(([a-z][a-z-]*)\))?/g) {
        push @refs, { ref => $1, gate => $2 // 'default' };
    }
    $rest =~ s/`[^`]+`(?:\s*\([a-z][a-z-]*\))?//g;
    $rest =~ s/[\s,;]+//g;
    return { kind => 'refs', refs => \@refs, rest => $rest };
}

# W15.3's trace records (scripts/trace/gen_trace.py reads the same): each area writes scripts/trace/w153/<area>.json
# for the rows it closes, and $AREAS gives each area the rows it owns. A record's row lists the tests that fail when the
# row breaks, each with a proof (the mutant it failed under, or the defect it caught, an entry of the record's
# `defects`), or an `na` reason; the record also lists equivalent mutants and fixed defects.
our $AREAS = 'scripts/trace/w153-areas.json';
our $RECORDS = 'scripts/trace/w153';
my %RECORD_KEYS = map { $_ => 1 } qw(rows equivalents defects note);
my %ROW_KEYS = map { $_ => 1 } qw(tests proof na note);
my %PROOF_KEYS = map { $_ => 1 } qw(test mutant defect failed note);
my @MUTANT_KEYS = qw(file line operator before after);
my %EQUIVALENT_KEYS = map { $_ => 1 } (@MUTANT_KEYS, 'why', 'target');
my @DEFECT_KEYS = qw(file record test);

# The Gap texts the generator writes for a claimed row's tests without a proof, and for those whose proofs are stale.
sub unproven_gap {
    my ($rel, @refs) = @_;
    return sprintf('no proof yet in its record (%s) that %s %s when the row breaks', $rel, join(', ', map { "`$_`" } @refs),
        @refs == 1 ? 'fails' : 'fail');
}
sub stale_gap {
    my ($rel, @refs) = @_;
    return sprintf('the proof of %s in its record (%s) no longer matches its file, which changed; prove %s again',
        join(', ', map { "`$_`" } @refs), $rel, @refs == 1 ? 'it' : 'them');
}

sub is_text { my ($v) = @_; return defined $v && !ref $v && (B::svref_2object(\$v)->FLAGS & B::SVp_POK()) ? 1 : 0 }
sub is_whole { my ($v) = @_; return defined $v && !ref $v && (B::svref_2object(\$v)->FLAGS & B::SVp_IOK()) && $v >= 1 }
sub is_true { my ($v) = @_; return ref($v) eq 'JSON::PP::Boolean' && $v }

# mutant_problems($m, \%allowed): what makes a mutant ({file, line, operator, before, after}) unreadable.
sub mutant_problems {
    my ($m, $allowed) = @_;
    return ('the mutant is an object {file, line, operator, before, after}') unless ref($m) eq 'HASH';
    my @problems = map { "unknown field `$_`" } grep { !$allowed->{$_} } sort keys %$m;
    my @missing = grep { !exists $m->{$_} } @MUTANT_KEYS;
    return (@problems, 'the mutant lacks ' . join(', ', @missing)) if @missing;
    my $path = $m->{file};
    if (!is_text($path) || $path eq '' || $path =~ m{^/} || grep { $_ eq '..' } split m{/}, $path) {
        push @problems, "the mutant's file is a path inside the repository";
    } elsif ($path =~ m{^Tests/} && $path !~ m{^Tests/Fixtures/}) {
        push @problems, "the mutant is of a test file ($path); a proof breaks the code the row guards";
    }
    push @problems, "the mutant's line is a whole number of at least 1" unless is_whole($m->{line});
    push @problems, "the mutant's operator is a lower-case name (negate-condition)"
        unless is_text($m->{operator}) && $m->{operator} =~ /^[a-z]+(?:-[a-z]+)*$/;
    if (!is_text($m->{before}) || $m->{before} !~ /\S/ || !is_text($m->{after})) {
        push @problems, "the mutant's before is the text it changes and its after what it wrote (empty for a removal)";
    } elsif ($m->{before} eq $m->{after}) {
        push @problems, "the mutant's after equals its before, so it changes nothing";
    }
    return @problems;
}

# stale($root, $m): whether a mutant's file is gone or no longer holds each line of the text it changed (reorder-awaits
# joins its two lines with ` / `).
sub stale {
    my ($root, $m) = @_;
    my $text = Lint::slurp("$root/$m->{file}");
    return 1 unless defined $text && $text ne '';
    my @pieces = split /\n/, $m->{before};
    @pieces = map { split m{ / } } @pieces if $m->{operator} eq 'reorder-awaits';
    for my $piece (@pieces) {
        $piece =~ s/^\s+|\s+$//g;
        next if $piece eq '';
        return 1 if index($text, $piece) < 0;
    }
    return 0;
}

# records($root, \%row_ids, $resolve): the rows the records claim, by id, as { key, rel, line, entry, unproven => [...],
# stale => [...] }, and the problems of the records, as ({ path, line, message }, ...). $resolve->($ref) gives the
# problem of a test reference, or undef when it names one test that runs. A record names only rows of the table
# (%row_ids) that its area owns and no other record claims.
sub records {
    my ($root, $row_ids, $resolve) = @_;
    my (@problems, %claims, %owner);
    my $add = sub { my ($rel, $line, $message) = @_; push @problems, { path => $rel, line => $line, message => $message } };
    my $areas_text = Lint::slurp("$root/$AREAS");
    if (defined $areas_text) {
        my $areas = eval { JSON::PP->new->decode($areas_text) };
        if (ref($areas) ne 'HASH' || grep { ref($_) ne 'ARRAY' || grep { !is_text($_) } @$_ } values %$areas) {
            $add->($AREAS, 1, 'the areas file is an object of area keys, each with the list of row ids it owns');
        } else {
            for my $key (sort keys %$areas) {
                for my $id (@{ $areas->{$key} }) {
                    if ($owner{$id}) { $add->($AREAS, 1, "row $id belongs to both $owner{$id} and $key"); next }
                    $owner{$id} = $key;
                }
            }
        }
    }
    my %areas = map { $_ => 1 } values %owner;
    opendir(my $dir, "$root/$RECORDS") or return (\%claims, \@problems);
    my @names = sort grep { /\.json$/ } readdir $dir;
    closedir $dir;
    for my $name (@names) {
        (my $key = $name) =~ s/\.json$//;
        my $rel = "$RECORDS/$name";
        if (!$areas{$key}) { $add->($rel, 1, "no area of $AREAS is called $key"); next }
        my $text = Lint::slurp("$root/$rel") // '';
        my @lines = split /\n/, $text;
        my $line_of = sub {
            my ($needle) = @_;
            for my $i (0 .. $#lines) { return $i + 1 if index($lines[$i], $needle) >= 0 }
            return 1;
        };
        my $record = eval { JSON::PP->new->decode($text) };
        if (!defined $record) {
            (my $why = $@ || 'unreadable') =~ s/,? at character offset.*//s;
            $add->($rel, 1, "the record is not JSON ($why)");
            next;
        }
        if (ref($record) ne 'HASH') { $add->($rel, 1, 'a record is an object {rows, equivalents, defects}'); next }
        $add->($rel, 1, "unknown field `$_`") for grep { !$RECORD_KEYS{$_} } sort keys %$record;
        my ($rows, $defects, $equivalents) = ($record->{rows} // {}, $record->{defects} // [], $record->{equivalents} // []);
        if (ref($rows) ne 'HASH' || ref($defects) ne 'ARRAY' || ref($equivalents) ne 'ARRAY') {
            $add->($rel, 1, 'rows is an object by row id, equivalents and defects are lists');
            next;
        }
        my %defect_tests;
        for my $i (0 .. $#$defects) {
            my $d = $defects->[$i];
            my $at = $line_of->('"defects"');
            if (ref($d) ne 'HASH' || join(',', sort keys %$d) ne join(',', @DEFECT_KEYS)) {
                $add->($rel, $at, "defects[$i]: a defect is {file, test, record}");
                next;
            }
            if (grep { !is_text($d->{$_}) || $d->{$_} !~ /\S/ } @DEFECT_KEYS) {
                $add->($rel, $at, "defects[$i]: file, test and record are text");
                next;
            }
            my $problem = $resolve->($d->{test});
            $add->($rel, $line_of->(qq{"$d->{test}"}), "defects[$i]: $problem") if defined $problem;
            $defect_tests{ $d->{test} } = 1;
        }
        for my $i (0 .. $#$equivalents) {
            my $e = $equivalents->[$i];
            my $at = $line_of->('"equivalents"');
            $add->($rel, $at, "equivalents[$i]: $_") for mutant_problems($e, \%EQUIVALENT_KEYS);
            $add->($rel, $at, "equivalents[$i]: an equivalent says why no test can tell it from the original")
                if ref($e) eq 'HASH' && !(is_text($e->{why}) && $e->{why} =~ /\S/);
        }
        for my $id (sort keys %$rows) {
            my $entry = $rows->{$id};
            my $at = $line_of->(qq{"$id"});
            my $before = @problems;
            my $say = sub { $add->($rel, $at, "row $id: $_[0]") };
            if (!$row_ids->{$id}) { $say->("the table has no row $id"); next }
            if (($owner{$id} // '') ne $key) { $say->('the row belongs to ' . ($owner{$id} // 'no area') . ", not $key"); next }
            if (ref($entry) ne 'HASH') { $say->('a row is an object {tests, proof, na, note}'); next }
            $say->("unknown field `$_`") for grep { !$ROW_KEYS{$_} } sort keys %$entry;
            my ($tests, $proofs, $na) = ($entry->{tests} // [], $entry->{proof} // [], $entry->{na});
            if (ref($tests) ne 'ARRAY' || ref($proofs) ne 'ARRAY' || (defined $na && !is_text($na))) {
                $say->('tests and proof are lists, na a reason or null');
                next;
            }
            if (defined $na && ($na !~ /\S/ || @$tests || @$proofs)) { $say->('an n/a row gives its reason and lists no test or proof'); next }
            if (defined $na && $na =~ /[|\n]/) { $say->('the n/a reason is one line without `|`, as the table cell holds it'); next }
            if (!defined $na && !@$tests) { $say->('the row lists no test and no n/a reason'); next }
            my %listed;
            for my $ref (@$tests) {
                if (!is_text($ref)) { $say->('a test is a string `Target/test`'); next }
                $say->('a test is listed twice') if $listed{$ref}++;
                my $problem = $resolve->($ref);
                $say->($problem) if defined $problem;
            }
            my (%proved, %fresh);
            for my $j (0 .. $#$proofs) {
                my $proof = $proofs->[$j];
                my $tell = sub { $say->("proof[$j]: $_[0]") };
                if (ref($proof) ne 'HASH') { $tell->('a proof is {test, mutant, failed} or {test, defect, failed}'); next }
                $tell->("unknown field `$_`") for grep { !$PROOF_KEYS{$_} } sort keys %$proof;
                my $test = $proof->{test} // '';
                $tell->("`$test` is not among the row's tests") unless is_text($test) && $listed{$test};
                $tell->('a proof is a run in which the test failed ("failed": true)') unless is_true($proof->{failed});
                if (exists $proof->{mutant} == exists $proof->{defect}) {
                    $tell->('a proof gives the mutant the test failed under or the defect it caught');
                    next;
                }
                if (exists $proof->{mutant}) {
                    my @bad = mutant_problems($proof->{mutant}, { map { $_ => 1 } @MUTANT_KEYS });
                    $tell->($_) for @bad;
                    next if @bad || !is_text($test);
                    $proved{$test} = 1;
                    $fresh{$test} = 1 unless stale($root, $proof->{mutant});
                    next;
                }
                if (!is_text($proof->{defect}) || $proof->{defect} !~ /\S/) { $tell->('the defect says what the test caught'); next }
                if (!$defect_tests{$test}) { $tell->("the record's defects have no entry for `$test`"); next }
                $proved{$test} = $fresh{$test} = 1;
            }
            # A row with a problem is the record's to fix; the table is judged against it once it reads.
            next if @problems > $before;
            my @texts = grep { is_text($_) } @$tests;
            $claims{$id} = { key => $key, rel => $rel, line => $at, entry => $entry, na => $na,
                unproven => [grep { !$proved{$_} } @texts], stale => [grep { $proved{$_} && !$fresh{$_} } @texts] };
        }
    }
    return (\%claims, \@problems);
}

# Type declarations a scope can open; `class` before `func`, `var` or `let` is a modifier.
my $TYPE = qr/\b(?:struct|class|enum|actor|extension|protocol)\s+(?!(?:func|var|let|subscript|init)\b)([A-Za-z_][A-Za-z0-9_.]*)/;
# An attribute's balanced argument list.
my $ARGS = qr/(\((?:[^()]++|(?-1))*\))/;

# scan_tests($rel, $code): the tests and the suite traits of one Swift file under Tests/, from its code view
# (comments removed, string contents blanked; Lint::Views::split_lines), as
# { tests => [{ name, line, types => [...], traits }], suites => [{ type, traits }] }. A test's types are the names of
# the types around it, outermost first (an extension's name as written, dots split); its traits are the argument list
# of its `@Test`, and a suite's those of the `@Suite` before its declaration.
sub scan_tests {
    my ($rel, $code) = @_;
    my $text = join("\n", @$code);
    my (@tests, @suites, @stack, $pending_type, $pending_suite, $pending_test);
    my @line_of;
    my $line = 1;
    while ($text =~ /\G(?:([^{}\n\@sceapf]+)|(\n)|(\{)|(\})|\@Test\b\s*$ARGS?|\@Suite\b\s*$ARGS?|$TYPE|\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)|(.))/gcs) {
        my ($plain, $newline, $open, $close, $test_args, $suite_args, $type, $func, $other) = ($1, $2, $3, $4, $5, $6, $7, $8, $9);
        my $matched = substr($text, $-[0], $+[0] - $-[0]);
        if (defined $newline) { $line++; next }
        next if defined $plain || defined $other;
        if (defined $open) {
            push @stack, $pending_type;
            $pending_type = undef;
            next;
        }
        if (defined $close) { pop @stack; next }
        $line += ($matched =~ tr/\n//);
        if (defined $type) {
            $pending_type = $type;
            if (defined $pending_suite) {
                push @suites, { type => (split /\./, $type)[-1], traits => $pending_suite };
                $pending_suite = undef;
            }
            next;
        }
        if (defined $func) {
            next unless defined $pending_test;
            my @types = map { split /\./ } grep { defined } @stack;
            push @tests, { name => $func, line => $line, types => \@types, traits => $pending_test };
            $pending_test = undef;
            next;
        }
        if (substr($matched, 0, 5) eq '@Test') { $pending_test = $test_args // ''; next }
        $pending_suite = $suite_args // '';
    }
    return { tests => \@tests, suites => \@suites };
}

# The test targets that no default suite runs, by module, and the gate their tests carry in the table.
my %MODULE_GATE = (FabricDesignTests => 'design', FabricPlatformChecks => 'platform');
# The targets a default suite other than `unit` runs whole (scripts/test.sh run_suite).
my %WHOLE = map { $_ => 1 } qw(FabricIntegrationTests FabricCapabilityTests FabricInteropTests FabricSystemTests FabricUITests FabricAppRoleTests);

# module_of($target): the module of a folder under Tests/.
sub module_of { return $_[0] eq 'Platform' ? 'FabricPlatformChecks' : $_[0] }

# gate($target, $file, $test, \%suite_traits): the suite that runs a test: `default` for one of the suites `all` runs
# (unit, integration, interop, calls, system, ui, locale), else `design`, `platform`, `keychain`, `gui`, `report` or
# `opt-in` (an `.enabled(if:)` or `.disabled(if:)` trait), or `disabled` for a test that never runs. The suite traits
# are those of every type of the target by name. Mirrors the filters of scripts/test.sh: the test ID holds the
# module, the types, the function and the file name.
sub gate {
    my ($target, $file, $test, $suite_traits) = @_;
    my $module = module_of($target);
    my $traits = $test->{traits};
    # A test's arguments come last in its `@Test`; a value among them (`Mode.disabled`) is no trait.
    $traits =~ s/\barguments\s*:.*//s;
    $traits .= ' ' . join(' ', @{ $suite_traits->{$_} || [] }) for @{ $test->{types} };
    return 'disabled' if $traits =~ /\.disabled\s*(?:\(\s*(?!if\s*:)[^)]*\)|(?![\s(]))/;
    return $MODULE_GATE{$module} if $MODULE_GATE{$module};
    return 'report' if $traits =~ /\.reportRun\b/;
    return 'opt-in' if $traits =~ /\.(?:enabled|disabled)\s*\(\s*if\s*:/;
    my $basename = (split m{/}, $file)[-1];
    my $id = join('/', "$module." . join('/', @{ $test->{types} }), "$test->{name}()", $basename);
    return 'default' if $WHOLE{$module};
    return 'default' if $id =~ /CallsTests(?:\/|$)/ || $id =~ /WireBytes/;
    return 'keychain' if $id =~ /Keychain/;
    return 'gui' if $id =~ /Gui/;
    return 'default';
}

1;
