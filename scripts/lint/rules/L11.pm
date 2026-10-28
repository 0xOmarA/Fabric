# L11 Statement plans (DC 2.2): once Sources hold `sql:` literals, a StatementPlanTests.swift prepares them and
# scripts/large-tables.txt names at least one table.
package Lint::Rule::L11;

use strict;
use warnings;

my $SQL = Lint::pattern('(^|[^A-Za-z0-9_])sql:[[:space:]]*"');

return {
    id => 'L11',
    bases => ['Sources'],
    whole_tree => 1,
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Sources/} },
    scan => sub {
        my ($file) = @_;
        return ([], (Lint::hits($file->code, $SQL) ? 1 : undef));
    },
    finish => sub {
        my ($context) = @_;
        return [] unless @{ $context->{facts} };
        my @findings;
        my $plans = grep { $_->{kind} eq 'swift' && $_->{rel} =~ m{^Tests/(?:.*/)?StatementPlanTests\.swift\z}s } @{ $context->{files} };
        push @findings, { key => 0, text => Lint::finding('L11', 'Tests', 1,
            'sql: literals exist but no StatementPlanTests.swift prepares them (DC 2.2)') } unless $plans;
        my $tables = Lint::slurp("$context->{root}/scripts/large-tables.txt");
        my $listed = defined $tables && length $tables && grep { !/^[\t\x0b\f\r ]*(#|$)/ } split /\n/, $tables;
        push @findings, { key => 1, text => Lint::finding('L11', 'scripts/large-tables.txt', 1,
            'sql: literals exist but scripts/large-tables.txt lists no table') } unless $listed;
        return \@findings;
    },
};
