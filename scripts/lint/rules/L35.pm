# L35 One composition (BB 1.7; agent access 2.6, 20.1 as AA-L5; CR-W12-110): the system suites test the composition
# that ships only if nothing else builds the server. In Sources/, `AccessServer` is constructed only in
# `AgentAccess.compose` (Sources/FabricAgentAccess/Composition/AgentAccess.swift), and `AgentAccess.compose` is called
# only by the agent's composition (Sources/FabricAgentRole/AgentAccessComposition.swift) and the test host's server
# (Sources/FabricHostKit/AgentAccess/HostAgentAccessServer.swift). Unit tests may build the server's parts themselves;
# Tests/ is not checked.
package Lint::Rule::L35;

use strict;
use warnings;

my $CONSTRUCTION = qr/(?<![A-Za-z0-9_.])AccessServer\s*(?:\.\s*init\s*)?\(/a;
my $COMPOSE = qr/(?<![A-Za-z0-9_])AgentAccess\s*\.\s*compose\s*\(/a;
my $HOME = 'Sources/FabricAgentAccess/Composition/AgentAccess.swift';
my %CALLERS = map { $_ => 1 } (
    'Sources/FabricAgentRole/AgentAccessComposition.swift',
    'Sources/FabricHostKit/AgentAccess/HostAgentAccessServer.swift',
);

return {
    id => 'L35',
    bases => ['Sources'],
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Sources/} },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $text = Lint::SwiftText::text($file);
        my $string = $text->{text};
        my @findings;
        while ($string =~ /$CONSTRUCTION/g) {
            my $at = $-[0];
            next if $rel eq $HOME && Lint::SwiftText::function_before($string, $at) eq 'compose';
            push @findings, { text => Lint::finding('L35', $rel, Lint::SwiftText::line_of($text, $at),
                "AccessServer constructed outside AgentAccess.compose; build agent access through AgentAccess.compose(_:) (agent access 2.6, AA-L5)") };
        }
        if (!$CALLERS{$rel}) {
            while ($string =~ /$COMPOSE/g) {
                push @findings, { text => Lint::finding('L35', $rel, Lint::SwiftText::line_of($text, $-[0]),
                    "AgentAccess.compose called outside the agent's composition and the test host's server (agent access 2.6, AA-L5)") };
            }
        }
        return (\@findings);
    },
};
