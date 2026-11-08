# L5 Secrets and consent (BB 7.3, BB 5.4, EI 1.6): reveal...() and withSecretBytes, DestructiveConsent and
# SealingKeyCreator are called only from the files their allowlists name.
package Lint::Rule::L5;

use strict;
use warnings;

my $REVEAL = Lint::pattern('(^|[^A-Za-z0-9_])(reveal[A-Za-z]*|withSecretBytes)[[:space:]]*(\(|\{)');
my $REVEAL_DECLARATION = Lint::pattern('func[[:space:]]+(reveal[A-Za-z]*|withSecretBytes)');
my $CONSENT = Lint::pattern('DestructiveConsent[[:space:]]*(\.[[:space:]]*init)?[[:space:]]*\(|\.[[:space:]]*init[[:space:]]*\([[:space:]]*confirming:');
my $SEALING = Lint::pattern('SealingKeyCreator[[:space:]]*(\.[[:space:]]*init)?[[:space:]]*\(');

return {
    id => 'L5',
    bases => ['Sources'],
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Sources/} },
    prepare => sub {
        Lint::path_list($_) for 'reveal-allowlist.txt', 'consent-allowlist.txt', 'sealing-creator-allowlist.txt';
    },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $nostr = $file->nostr;
        my @findings;
        if (!Lint::Lists::in_path_list(Lint::path_list('reveal-allowlist.txt'), $rel)) {
            for my $number (Lint::hits($nostr, $REVEAL)) {
                next if $nostr->[$number - 1] =~ $REVEAL_DECLARATION;
                push @findings, { text => Lint::finding('L5', $rel, $number,
                    'reveal or withSecretBytes call outside scripts/reveal-allowlist.txt (BB 7.3)') };
            }
        }
        if (!Lint::Lists::in_path_list(Lint::path_list('consent-allowlist.txt'), $rel)) {
            push @findings, map { { text => Lint::finding('L5', $rel, $_,
                'DestructiveConsent constructed outside scripts/consent-allowlist.txt (BB 5.4)') } } Lint::hits($nostr, $CONSENT);
        }
        if (!Lint::Lists::in_path_list(Lint::path_list('sealing-creator-allowlist.txt'), $rel)) {
            push @findings, map { { text => Lint::finding('L5', $rel, $_,
                'SealingKeyCreator constructed outside scripts/sealing-creator-allowlist.txt (EI 1.6)') } } Lint::hits($nostr, $SEALING);
        }
        return (\@findings);
    },
};
