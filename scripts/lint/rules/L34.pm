# L34 Descriptors only (BB 1.7; agent access 17.5, 20.1 as AA-L4; CR-W12-110): the generic tests read the catalog as
# metadata and never build the server, so the wire contract they pin is what agents see. A file of
# Tests/FabricSystemTests/AgentAccess/ that imports FabricAgentAccess (never `@testable`) names, of the types the
# FabricAgentAccess target declares, only the descriptor types: `AccessCatalog` (for `production()` and its
# `descriptors`), `AccessToolDescriptor`, `GateFact`, `RaiseDescriptor`, `RoomGateDescriptor` and the event-kind and
# resource descriptors (`EventKindDescriptor`, `ResourceDescriptor`). The declared types are read from
# Sources/FabricAgentAccess/, so the rule sees the whole tree whichever files changed.
package Lint::Rule::L34;

use strict;
use warnings;

my %ALLOWED = map { $_ => 1 } qw(AccessCatalog AccessToolDescriptor GateFact RaiseDescriptor RoomGateDescriptor EventKindDescriptor ResourceDescriptor);
my $DECLARED = qr/(?<![A-Za-z0-9_.@])(?:struct|enum|class|actor|protocol|typealias)\s+([A-Z][A-Za-z0-9_]*)/a;
my $IMPORT = qr/^\s*(\@testable\s+)?import\s+FabricAgentAccess\s*$/a;
my $IDENTIFIER = qr/(?<![A-Za-z0-9_.])([A-Z][A-Za-z0-9_]*)/a;
my $TESTS = qr{^Tests/FabricSystemTests/AgentAccess/};

return {
    id => 'L34',
    bases => ['Sources/FabricAgentAccess'],
    whole_tree => 1,
    wants => sub {
        my ($rel, $kind) = @_;
        return $kind eq 'swift' && ($rel =~ m{^Sources/FabricAgentAccess/} || $rel =~ $TESTS);
    },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $code = $file->code;
        if ($rel =~ m{^Sources/}) {
            my %names;
            for my $line (@$code) {
                $names{$1} = 1 while $line =~ /$DECLARED/g;
            }
            return ([], { kind => 'declares', names => [sort keys %names] });
        }
        my ($imports, $testable, @uses);
        for my $index (0 .. $#$code) {
            if ($code->[$index] =~ $IMPORT) {
                $imports = $index + 1;
                $testable = $index + 1 if $1;
                next;
            }
            push @uses, [$index + 1, $1] while $code->[$index] =~ /$IDENTIFIER/g;
        }
        return ([]) unless $imports;
        my @findings;
        push @findings, { text => Lint::finding('L34', $rel, $testable,
            'the agent-access system tests import FabricAgentAccess without @testable: they read descriptors only (agent access 17.5, AA-L4)') } if $testable;
        return (\@findings, { kind => 'uses', uses => \@uses });
    },
    finish => sub {
        my ($context) = @_;
        my (%declared, @users);
        for my $fact (@{ $context->{facts} }) {
            my ($key, $rel, $value) = @$fact;
            if ($value->{kind} eq 'declares') { $declared{$_} = 1 for @{ $value->{names} } }
            else { push @users, [$rel, $value->{uses}] }
        }
        my @findings;
        for my $user (sort { $a->[0] cmp $b->[0] } @users) {
            my ($rel, $uses) = @$user;
            my %reported;
            for my $use (@$uses) {
                my ($line, $name) = @$use;
                next unless $declared{$name} && !$ALLOWED{$name};
                next if $reported{"$line:$name"}++;
                push @findings, { text => Lint::finding('L34', $rel, $line,
                    "$name is FabricAgentAccess's, not a descriptor type; the generic tests read only the catalog's descriptors (agent access 17.5, AA-L4)"),
                    path => $rel, symbol => $name };
            }
        }
        return \@findings;
    },
};
