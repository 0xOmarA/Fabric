# Dumps what lint L43 reads (scripts/lint/lib/Lint/Trace.pm) as JSON for scripts/trace/gen_trace.py: the requirement
# ids and their rows, every @Test function under Tests/ with the gate its suites give it, and the trace table's rows.
#
# Run from the repository root (gen_trace.py's header gives the whole pipeline):
#
#     perl scripts/trace/dump.pl . > .build/trace/dump.json
use strict; use warnings;
use FindBin; use lib "$FindBin::Bin/../lint/lib";
package Lint;
sub slurp { my ($p) = @_; open(my $fh, '<:raw', $p) or return undef; local $/; my $c = <$fh>; return $c // '' }
package main;
use Lint::Views; use Lint::Trace; use JSON::PP; use File::Find;
my $root = $ARGV[0];
my ($reqs, $errs) = Lint::Trace::requirements($root);
my (@files);
find({ no_chdir => 1, wanted => sub {
  if (-d $_ && /\/Fixtures$/) { $File::Find::prune = 1; return }
  push @files, $_ if /\.swift$/ }}, "$root/Tests");
my (%traits, @tests);
for my $path (sort @files) {
  (my $rel = $path) =~ s{^\Q$root\E/}{};
  next unless $rel =~ m{^Tests/([^/]+)/};
  my $target = $1;
  my $lines = Lint::Trace::read_lines($root, $rel);
  my $code = Lint::Views::split_lines($lines)->{code};
  my $f = Lint::Trace::scan_tests($rel, $code);
  push @{ $traits{$target}{ $_->{type} } }, $_->{traits} for @{ $f->{suites} };
  push @tests, { %$_, file => $rel, target => $target } for @{ $f->{tests} };
}
for my $t (@tests) { $t->{gate} = Lint::Trace::gate($t->{target}, $t->{file}, $t, $traits{ $t->{target} } || {}); }
my $rows = Lint::Trace::trace_rows($root) || [];
print JSON::PP->new->canonical->encode({ requirements => $reqs, errors => $errs, tests => \@tests, rows => $rows });
