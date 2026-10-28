# Fixture rule of LintEngineTests: every `forbiddenCall(<name>)` in a Sources file is a finding whose symbol is
# <name>. It declares an allowlist and a debt list (scripts/allow/L91.txt, scripts/debt/L91.txt) without folder
# entries, so the tests exercise the engine's list mechanics on a rule of their own.
package Lint::Rule::L91;

use strict;
use warnings;

my $CALL = qr/forbiddenCall\(([A-Za-z]+)\)/;

return {
    id => 'L91',
    bases => ['Sources'],
    lists => { allow => 1, debt => 1, folders => 0 },
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Sources/} },
    scan => sub {
        my ($file) = @_;
        my $code = $file->nostr;
        my @findings;
        for my $number (1 .. scalar @$code) {
            next unless $code->[$number - 1] =~ $CALL;
            push @findings, {
                text => Lint::finding('L91', $file->rel, $number, "forbiddenCall($1)"), path => $file->rel, symbol => $1,
            };
        }
        return (\@findings);
    },
};
