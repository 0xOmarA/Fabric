# L38 Generated indexes (BB 1.7; agent access 5.8, 17.5, 20.1 as AA-L8; CR-W12-105, CR-W12-110): the production
# catalog's index `Sources/FabricAgentAccess/Catalog/Generated/ProductionCatalogIndex.swift` equals what
# scripts/generate-catalog-index.sh writes from Tools/, Events/Kinds/ and Resources/Production/, and the generic tests'
# index `Tests/FabricSystemTests/AgentAccess/Support/Generated/ToolCaseIndex.swift` equals what
# scripts/generate-tool-case-index.sh writes from the scenario files. A tool's file and a tool's scenario file are
# their whole registrations, so nobody edits either index by hand and every lint run compares both. The rule runs the
# generators of the repository lint belongs to (`--check`, which writes nothing) over the checked root's folders, so a
# fixture root needs no copy of the scripts; a root without one of the folders has nothing of that half to compare.
package Lint::Rule::L38;

use strict;
use warnings;

# The two indexes: the folder the generator reads, the index under it, and the generator.
my @INDEXES = (
    { source => 'Sources/FabricAgentAccess', index => 'Catalog/Generated/ProductionCatalogIndex.swift',
      script => 'scripts/generate-catalog-index.sh', from => 'the tool, event-kind and resource files' },
    { source => 'Tests/FabricSystemTests/AgentAccess', index => 'Support/Generated/ToolCaseIndex.swift',
      script => 'scripts/generate-tool-case-index.sh', from => 'the scenario files' },
);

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
                my %status;
                for my $entry (@present) {
                    # --check exits 1 when the index differs, which is the normal way to report a finding.
                    my $check = $tools->run(['/bin/bash', "$own/$entry->{script}", '--source', "$root/$entry->{source}", '--check'], okmax => 1);
                    $status{ $entry->{source} } = $check->{ok} ? $check->{status} : -1;
                }
                return \%status;
            },
        };
    },
    finish => sub {
        my ($context) = @_;
        my $job = $context->{jobs}{'generated-indexes'};
        return [] unless $job && ref $job->{result} eq 'HASH';
        my @findings;
        for my $entry (@INDEXES) {
            my $status = $job->{result}{ $entry->{source} };
            next unless defined $status && $status == 1;
            my $rel = "$entry->{source}/$entry->{index}";
            push @findings, {
                text => Lint::finding('L38', $rel, 1, "the generated index differs from what $entry->{script} writes from $entry->{from}; run $entry->{script} (agent access 20.1, AA-L8)"),
                path => $rel, symbol => 'index',
            };
        }
        return \@findings;
    },
};
