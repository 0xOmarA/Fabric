# Only the app may write grants. The background service must never build destructive consent.
package Lint::Rule::L36;

use strict;
use warnings;

my $AGENT = qr{^Sources/(?:FabricAgentAccess|FabricAgentRole|FabricPlatform/AgentAccess)/};
my $APP_WRITERS = qr/(?<![A-Za-z0-9_])(AccessGrantWriter)(?![A-Za-z0-9_])/a;
my $ANCHOR_WRITERS = qr/(?<![A-Za-z0-9_])(KeychainGrantAnchorWriter|GrantAnchorWriting)(?![A-Za-z0-9_])/a;
my $ANCHOR_HOME = 'Sources/FabricPlatform/AgentAccess/KeychainGrantAnchorWriter.swift';

return {
    id => 'L36',
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ $AGENT },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $code = $file->code;
        my @findings;
        for my $index (0 .. $#$code) {
            while ($code->[$index] =~ /$APP_WRITERS/g) {
                push @findings, { text => Lint::finding('L36', $rel, $index + 1,
                    "$1 is the app's; agent-process code never writes grants or builds consent (agent access 4.3, 4.7, AA-L6)") };
            }
            next if $rel eq $ANCHOR_HOME;
            while ($code->[$index] =~ /$ANCHOR_WRITERS/g) {
                push @findings, { text => Lint::finding('L36', $rel, $index + 1,
                    "$1 writes the grant anchor; agent-process code reads it only through KeychainGrantAnchor (agent access 4.3, AA-L6)") };
            }
        }
        return (\@findings);
    },
    finish => sub {
        my ($context) = @_;
        open(my $fh, '<', "$context->{root}/scripts/consent-allowlist.txt") or return [];
        my @findings;
        my $number = 0;
        while (my $entry = <$fh>) {
            $number++;
            chomp $entry;
            $entry =~ s/#.*//s;
            $entry =~ s/^\s+|\s+$//g;
            next unless $entry =~ m{/(?:FabricAgentAccess|AgentAccess)/};
            push @findings, { text => Lint::finding('L36', 'scripts/consent-allowlist.txt', $number,
                "$entry may not build destructive consent") };
        }
        close $fh;
        return \@findings;
    },
};
