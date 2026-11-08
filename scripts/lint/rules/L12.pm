# L12 Read evidence (PN 1.11.3): ReadEvidence initialisers only in the files of scripts/read-evidence-allowlist.txt.
package Lint::Rule::L12;

use strict;
use warnings;

my $EVIDENCE = Lint::pattern('(^|[^A-Za-z0-9_])ReadEvidence[[:space:]]*(\.[[:space:]]*init)?[[:space:]]*\(|\.[[:space:]]*init[[:space:]]*\([[:space:]]*(seen|userAction):');

return {
    id => 'L12',
    bases => ['Sources'],
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Sources/} },
    prepare => sub { Lint::path_list('read-evidence-allowlist.txt') },
    scan => sub {
        my ($file) = @_;
        return ([]) if Lint::Lists::in_path_list(Lint::path_list('read-evidence-allowlist.txt'), $file->rel);
        return ([map { { text => Lint::finding('L12', $file->rel, $_,
            'ReadEvidence initialiser outside scripts/read-evidence-allowlist.txt (PN 1.11.3)') } } Lint::hits($file->nostr, $EVIDENCE)]);
    },
};
