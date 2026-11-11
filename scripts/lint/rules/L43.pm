# L43 Trace table (PLAN W15.1; docs/TRACE.md): every requirement id of the design documents has a row in
# docs/TRACE.md, every row names a requirement (or is one of the table's own capability rows), and every test a row
# names exists and runs: in a default suite of scripts/test.sh, or in the suite its gate names (scripts/lint/lib/Lint/
# Trace.pm reads the documents, the tests and the rows). A row without tests says why: `n/a: <reason>` for a rule no
# test can break, or `none` with the package that owes the test in its Gap cell. A requirement whose test column says
# its design still owes a count test ("*Report only* until a count test lands", "not yet gated", "(owed by run-17
# S-CALLS)") is never n/a.
package Lint::Rule::L43;

use strict;
use warnings;
use Lint::Trace;

my %GATES = map { $_ => 1 } qw(default design platform keychain gui report opt-in);
my $OWNER = qr/^W\d+\.\d+[a-z]?:\s*\S/;

return {
    id => 'L43',
    whole_tree => 1,
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Tests/[^/]+/} },
    scan => sub {
        my ($file) = @_;
        my $found = Lint::Trace::scan_tests($file->rel, $file->l16->{code});
        return ([]) unless @{ $found->{tests} } || @{ $found->{suites} };
        return ([], $found);
    },
    finish => sub {
        my ($context) = @_;
        my $root = $context->{root};
        my ($requirements, $errors) = Lint::Trace::requirements($root);
        my $rows = Lint::Trace::trace_rows($root);
        my @findings;
        my $add = sub {
            my ($path, $line, $message) = @_;
            push @findings, { text => Lint::finding('L43', $path, $line, $message), path => $path };
        };
        $add->($_->{path}, $_->{line}, $_->{message}) for @$errors;
        return \@findings unless @$requirements || $rows;
        if (!$rows) {
            $add->($Lint::Trace::TRACE, 1, 'the trace table is missing; every requirement of the design documents needs a row (PLAN W15.1)');
            return \@findings;
        }

        # The tests of every target, by target and name, and the traits of every suite type, by target and name.
        my (%tests, %traits);
        for my $fact (@{ $context->{facts} }) {
            my (undef, $rel, $value) = @$fact;
            my ($target) = $rel =~ m{^Tests/([^/]+)/};
            push @{ $traits{$target}{ $_->{type} } }, $_->{traits} for @{ $value->{suites} };
            push @{ $tests{$target}{ $_->{name} } }, { %$_, file => $rel } for @{ $value->{tests} };
        }

        my (%row_of, %required);
        $required{ $_->{id} } //= $_ for @$requirements;
        for my $row (@$rows) {
            my ($id, $line) = ($row->{id}, $row->{line});
            if (!Lint::Trace::row_id_ok($id)) {
                $add->($Lint::Trace::TRACE, $line, "`$id` is not a row id (letters, digits, dashes and dots, such as BB-A1)");
                next;
            }
            if ($row_of{$id}) {
                $add->($Lint::Trace::TRACE, $line, "row $id repeats the row on line $row_of{$id}");
                next;
            }
            $row_of{$id} = $line;
            if (!$required{$id} && $id !~ $Lint::Trace::OWN_ROWS) {
                $add->($Lint::Trace::TRACE, $line, "row $id names no requirement of the design documents; delete it or fix its id");
            }
            my $gap = $row->{gap};
            if ($gap ne '' && $gap !~ $OWNER) {
                $add->($Lint::Trace::TRACE, $line, "row $id: a gap starts with the package that closes it (`W15.3: why`)");
            }
            my $cell = Lint::Trace::tests_cell($row->{tests});
            if ($cell->{kind} eq 'none') {
                $add->($Lint::Trace::TRACE, $line, "row $id names no test and no gap; name its tests or the package that owes them") if $gap eq '';
                next;
            }
            if ($cell->{kind} eq 'na') {
                $add->($Lint::Trace::TRACE, $line, "row $id: n/a needs a reason") if $cell->{reason} !~ /\S/;
                my $owed = $required{$id} ? Lint::Trace::owed_count($required{$id}) : undef;
                $add->($Lint::Trace::TRACE, $line, "row $id is n/a, but its design still owes a count test (\"$owed\"); "
                    . "write its tests or `none`, and the owed test in its Gap (traceRuleRefusesNotApplicableWhileACountTestIsOwed)") if defined $owed;
                next;
            }
            if (!@{ $cell->{refs} } || $cell->{rest} ne '') {
                $add->($Lint::Trace::TRACE, $line, "row $id: the Tests cell holds `Target/test` references separated by commas, `n/a: reason` or `none`");
                next;
            }
            for my $entry (@{ $cell->{refs} }) {
                my ($ref, $marked) = ($entry->{ref}, $entry->{gate});
                my @parts = split m{/}, $ref;
                if (@parts < 2 || grep { $_ !~ /^[A-Za-z_][A-Za-z0-9_]*$/ } @parts) {
                    $add->($Lint::Trace::TRACE, $line, "row $id: `$ref` is not a test reference (Target/test or Target/Suite/test)");
                    next;
                }
                my ($target, $name, @suite) = ($parts[0], $parts[-1], @parts[1 .. $#parts - 1]);
                my @candidates = @{ $tests{$target}{$name} || [] };
                if (@suite) {
                    my $want = join('/', @suite);
                    @candidates = grep { my $types = join('/', @{ $_->{types} }); $types eq $want || $types =~ m{/\Q$want\E$} } @candidates;
                }
                if (!@candidates) {
                    $add->($Lint::Trace::TRACE, $line, "row $id: `$ref` names no test of Tests/$target (traceTableNamesOnlyExistingTests)");
                    next;
                }
                if (@candidates > 1) {
                    my $where = join(', ', map { "$_->{file}:$_->{line}" } @candidates);
                    $add->($Lint::Trace::TRACE, $line, "row $id: `$ref` names " . scalar(@candidates) . " tests ($where); name the suite, Target/Suite/test");
                    next;
                }
                my $test = $candidates[0];
                my $runs = Lint::Trace::gate($target, $test->{file}, $test, $traits{$target} || {});
                if ($runs eq 'disabled') {
                    $add->($Lint::Trace::TRACE, $line, "row $id: `$ref` is disabled, so it never runs ($test->{file}:$test->{line})");
                    next;
                }
                if (!$GATES{$marked}) {
                    $add->($Lint::Trace::TRACE, $line, "row $id: `$ref` carries the unknown gate ($marked); gates are " . join(', ', grep { $_ ne 'default' } sort keys %GATES));
                    next;
                }
                next if $runs eq $marked;
                if ($runs eq 'default') {
                    $add->($Lint::Trace::TRACE, $line, "row $id: `$ref` runs in a default suite; drop its ($marked)");
                } else {
                    $add->($Lint::Trace::TRACE, $line, "row $id: `$ref` runs only in the $runs suite; write `$ref` ($runs)");
                }
            }
        }
        # W15.3's records: each is readable, claims only rows of the table its area owns and no other record claims,
        # names tests that exist and run, and the table shows what it says (the generator was run after it changed).
        my %row_ids = (%required, map { $_->{id} =~ $Lint::Trace::OWN_ROWS ? ($_->{id} => 1) : () } @$rows);
        my $resolve = sub {
            my ($ref) = @_;
            my @parts = split m{/}, $ref;
            return "`$ref` is not a test reference (Target/test or Target/Suite/test)"
                if @parts < 2 || grep { $_ !~ /^[A-Za-z_][A-Za-z0-9_]*$/ } @parts;
            my ($target, $name, @suite) = ($parts[0], $parts[-1], @parts[1 .. $#parts - 1]);
            my @candidates = @{ $tests{$target}{$name} || [] };
            if (@suite) {
                my $want = join('/', @suite);
                @candidates = grep { my $types = join('/', @{ $_->{types} }); $types eq $want || $types =~ m{/\Q$want\E$} } @candidates;
            }
            return "`$ref` names no test of Tests/$target" unless @candidates;
            return "`$ref` names " . scalar(@candidates) . ' tests; write it Target/Suite/test' if @candidates > 1;
            return "`$ref` is disabled, so it never runs" if Lint::Trace::gate($target, $candidates[0]{file}, $candidates[0], $traits{$target} || {}) eq 'disabled';
            return undef;
        };
        my ($claims, $problems) = Lint::Trace::records($root, \%row_ids, $resolve);
        $add->($_->{path}, $_->{line}, $_->{message}) for @$problems;
        my %table = map { ($_->{id} => $_) } grep { Lint::Trace::row_id_ok($_->{id}) } @$rows;
        for my $id (sort keys %$claims) {
            my ($claim, $row) = ($claims->{$id}, $table{$id});
            next unless $row;
            my $cell = Lint::Trace::tests_cell($row->{tests});
            my $stale = "row $id: its Tests cell is not what its record $claim->{rel} lists; regenerate docs/TRACE.md (scripts/trace/gen_trace.py)";
            if (defined $claim->{na}) {
                (my $want = $claim->{na}) =~ s/^\s+|\s+$//g;
                $add->($Lint::Trace::TRACE, $row->{line}, $stale) unless $cell->{kind} eq 'na' && $cell->{reason} eq $want;
                next;
            }
            my @shown = $cell->{kind} eq 'refs' ? map { $_->{ref} } @{ $cell->{refs} } : ();
            if (join("\n", @shown) ne join("\n", grep { !ref } @{ $claim->{entry}{tests} })) {
                $add->($Lint::Trace::TRACE, $row->{line}, $stale);
                next;
            }
            my @owed = ((@{ $claim->{unproven} } ? Lint::Trace::unproven_gap($claim->{rel}, @{ $claim->{unproven} }) : ()),
                        (@{ $claim->{stale} } ? Lint::Trace::stale_gap($claim->{rel}, @{ $claim->{stale} }) : ()));
            my $shows = grep { index($row->{gap}, $_) >= 0 } @owed;
            my $extra = $row->{gap} =~ /no proof yet in its record|no longer matches its file/ && !@owed;
            $add->($Lint::Trace::TRACE, $row->{line}, "row $id: its Gap does not name the tests that its record $claim->{rel} has no proof "
                . 'of, or a stale one; regenerate docs/TRACE.md (scripts/trace/gen_trace.py)') if $shows != @owed || $extra;
        }

        # A grouped cell (PN 2.3's `MP1 to MP9, MP11`) puts several ids on one line; they print in id order.
        for my $requirement (sort { $a->{path} cmp $b->{path} || $a->{line} <=> $b->{line} || $a->{id} cmp $b->{id} } values %required) {
            next if $row_of{ $requirement->{id} };
            $add->($requirement->{path}, $requirement->{line}, "$requirement->{id} has no row in $Lint::Trace::TRACE (everyRequirementHasARow)");
        }
        return \@findings;
    },
};
