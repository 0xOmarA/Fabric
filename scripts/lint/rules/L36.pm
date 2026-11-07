# L36 Consent and grants (BB 1.7; agent access 4.3, 4.7, 20.1 as AA-L6; CR-W12-108, CR-W12-110): only the app writes
# grants and builds destructive consent. No file of FabricAgentAccess, FabricAgentRole or FabricPlatform/AgentAccess
# names `AccessGrantWriter` or `StepConsentSubmitter` in code; none of them but
# Sources/FabricPlatform/AgentAccess/KeychainGrantAnchorWriter.swift, the app's writer of the grant anchor, names
# `KeychainGrantAnchorWriter` or `GrantAnchorWriting`, so the agent reads the anchor only through
# `KeychainGrantAnchor`; and the only agent-access file (a path with a `FabricAgentAccess` or `AgentAccess` folder) on
# scripts/consent-allowlist.txt is Sources/FabricRuntime/AgentAccess/AppSide/StepConsentSubmitter.swift.
package Lint::Rule::L36;

use strict;
use warnings;

my $AGENT = qr{^Sources/(?:FabricAgentAccess|FabricAgentRole|FabricPlatform/AgentAccess)/};
my $APP_WRITERS = qr/(?<![A-Za-z0-9_])(AccessGrantWriter|StepConsentSubmitter)(?![A-Za-z0-9_])/a;
my $ANCHOR_WRITERS = qr/(?<![A-Za-z0-9_])(KeychainGrantAnchorWriter|GrantAnchorWriting)(?![A-Za-z0-9_])/a;
my $ANCHOR_HOME = 'Sources/FabricPlatform/AgentAccess/KeychainGrantAnchorWriter.swift';
my $SUBMITTER = 'Sources/FabricRuntime/AgentAccess/AppSide/StepConsentSubmitter.swift';

return {
    id => 'L36',
    bases => ['Sources/FabricAgentAccess'],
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
            next unless $entry =~ m{/(?:FabricAgentAccess|AgentAccess)/} && $entry ne $SUBMITTER;
            push @findings, { text => Lint::finding('L36', 'scripts/consent-allowlist.txt', $number,
                "$entry may not build consent: $SUBMITTER is the only agent-access file on the consent allowlist (agent access 4.7, AA-L6)") };
        }
        close $fh;
        return \@findings;
    },
};
