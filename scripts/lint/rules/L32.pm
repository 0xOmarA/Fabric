# L32 Reveal (BB 1.7; agent access 13, 20.1 as AA-L2; CR-W12-110): user text and secrets leave agent access only
# through the edge text values. No tool body reveals: Sources/FabricAgentAccess/Tools/ has no `reveal...(` or
# `withSecretBytes` call (L5 refuses them outside scripts/reveal-allowlist.txt; this rule refuses them in the tools'
# folder even if the allowlist named a tool's file), and Sources/FabricAgentAccess/Wire/TextValues.swift is the only
# file of the FabricAgentAccess target on scripts/reveal-allowlist.txt.
package Lint::Rule::L32;

use strict;
use warnings;

my $REVEAL = Lint::pattern('(^|[^A-Za-z0-9_])(reveal[A-Za-z]*|withSecretBytes)[[:space:]]*(\(|\{)');
my $REVEAL_DECLARATION = Lint::pattern('func[[:space:]]+(reveal[A-Za-z]*|withSecretBytes)');
my $ONLY = 'Sources/FabricAgentAccess/Wire/TextValues.swift';

return {
    id => 'L32',
    bases => ['Sources/FabricAgentAccess/Tools'],
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Sources/FabricAgentAccess/Tools/} },
    scan => sub {
        my ($file) = @_;
        my $nostr = $file->nostr;
        my @findings;
        for my $number (Lint::hits($nostr, $REVEAL)) {
            next if $nostr->[$number - 1] =~ $REVEAL_DECLARATION;
            push @findings, { text => Lint::finding('L32', $file->rel, $number,
                "reveal or withSecretBytes in a tool body; user text leaves agent access only through $ONLY (agent access 13, AA-L2)") };
        }
        return (\@findings);
    },
    finish => sub {
        my ($context) = @_;
        my $list = "$context->{root}/scripts/reveal-allowlist.txt";
        open(my $fh, '<', $list) or return [];
        my @findings;
        my $number = 0;
        while (my $entry = <$fh>) {
            $number++;
            chomp $entry;
            $entry =~ s/#.*//s;
            $entry =~ s/^\s+|\s+$//g;
            next unless $entry =~ m{^Sources/FabricAgentAccess/} && $entry ne $ONLY;
            push @findings, { text => Lint::finding('L32', 'scripts/reveal-allowlist.txt', $number,
                "$entry may not reveal: $ONLY is the only FabricAgentAccess file on the reveal allowlist (agent access 13, AA-L2)") };
        }
        close $fh;
        return \@findings;
    },
};
