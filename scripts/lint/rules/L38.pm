# L38 Generated indexes (BB 1.7; agent access 5.8, 17.5, 20.1 as AA-L8; CR-W12-105, CR-W12-110, CR-W12-113): the
# production catalog's index `Sources/FabricAgentAccess/Catalog/Generated/ProductionCatalogIndex.swift` equals what
# scripts/generate-catalog-index.sh writes from Tools/, Events/Kinds/ and Resources/Production/, and the generic tests'
# index `Tests/FabricSystemTests/AgentAccess/Support/Generated/ToolCaseIndex.swift` and generated suites
# `Tests/FabricSystemTests/AgentAccess/Generic/Generated/<Body>/<Provider><Body>Tests.swift` equal what
# scripts/generate-tool-case-index.sh writes from the scenario files and the body files of Generic/. A tool's file, a
# tool's scenario file and a body file are their whole registrations, so nobody edits a generated file by hand and every
# lint run compares them all: a stale, missing or hand-edited generated suite is a finding of its own file, as is a
# suite no body file and provider asks for any more. The rule runs the generators of the repository lint belongs to
# (`--check`, which writes nothing) over the checked root's folders, so a fixture root needs no copy of the scripts; a
# root without one of the folders has nothing of that half to compare.
package Lint::Rule::L38;

use strict;
use warnings;

# The generated files: the folder the generator reads, its index under it, and the generator. A generator whose
# `--check` prints the stale files' paths (relative to the folder) on standard output gets a finding for each; one that
# prints none gets one finding at its index.
my @INDEXES = (
    { source => 'Sources/FabricAgentAccess', index => 'Catalog/Generated/ProductionCatalogIndex.swift',
      script => 'scripts/generate-catalog-index.sh', from => 'the tool, event-kind and resource files' },
    { source => 'Tests/FabricSystemTests/AgentAccess', index => 'Support/Generated/ToolCaseIndex.swift',
      script => 'scripts/generate-tool-case-index.sh', from => 'the scenario files' },
);

# The generic tests' generated suites, under the second source.
my $SUITES = qr{^Generic/Generated/};

return {
    id => 'L38',
    tools => sub {
        my ($context) = @_;
        my $root = $context->{root};
        my $own = $context->{own_root};
        my @present = grep { -d "$root/$_->{source}" } @INDEXES;
        return () unless @present;
        return {
            name => 'generated-indexes',
            run => sub {
                my ($tools) = @_;
                my %result;
                for my $entry (@present) {
                    # --check exits 1 when a generated file differs, which is the normal way to report a finding.
                    my $check = $tools->run(['/bin/bash', "$own/$entry->{script}", '--source', "$root/$entry->{source}", '--check'], okmax => 1);
                    my @stale = $check->{ok} ? grep { length } split /\n/, (Lint::slurp($check->{out}) // '') : ();
                    $result{ $entry->{source} } = { status => $check->{ok} ? $check->{status} : -1, stale => \@stale };
                }
                return \%result;
            },
        };
    },
    finish => sub {
        my ($context) = @_;
        my $job = $context->{jobs}{'generated-indexes'};
        return [] unless $job && ref $job->{result} eq 'HASH';
        my @findings;
        for my $entry (@INDEXES) {
            my $result = $job->{result}{ $entry->{source} };
            next unless $result && $result->{status} == 1;
            my @stale = @{ $result->{stale} };
            @stale = ($entry->{index}) unless @stale;
            for my $path (@stale) {
                my $rel = "$entry->{source}/$path";
                my $text = $path =~ $SUITES
                    ? "the generated suite is stale, missing or edited by hand: it differs from what $entry->{script} writes from the body files and the scenario files; run $entry->{script} (agent access 17.5, 20.1, AA-L8)"
                    : "the generated index differs from what $entry->{script} writes from $entry->{from}; run $entry->{script} (agent access 20.1, AA-L8)";
                push @findings, { text => Lint::finding('L38', $rel, 1, $text), path => $rel, symbol => $path =~ $SUITES ? 'suite' : 'index' };
            }
        }
        return \@findings;
    },
};
