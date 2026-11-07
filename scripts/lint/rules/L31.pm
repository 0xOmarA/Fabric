# L31 Scenarios (BB 1.7; agent access 17.4, 20.1 as AA-L1; CR-W12-110): every tool of the production catalog has its
# scenario file. For each `enum` or `struct` in Sources/FabricAgentAccess/Tools/*.swift that conforms to QueryTool,
# PagedTool, CommandTool or OperationTool (the declarations scripts/generate-catalog-index.sh lists, so every one is
# in the catalog, L38), `Tests/FabricSystemTests/AgentAccess/Tools/<Type>ToolTests.swift` exists, names the tool's
# wire name (its `static let name: ToolName = "..."`) in a string literal, which is how a test calls it, and registers
# its `ToolCase` (`extension <Type>ToolTests: ToolCaseProvider` or `struct <Type>ToolTests: ToolCaseProvider`), the
# only test data the generic tests need from it. A tool's file and its scenario file are matched by type name, so the
# rule sees the whole tree whichever files changed.
package Lint::Rule::L31;

use strict;
use warnings;

# A tool declaration at the start of a line, as the catalog generator matches it.
my $TOOL = qr/^\s*(?:package |public |internal )?(?:enum|struct)\s+([A-Za-z_][A-Za-z0-9_]*)\s*:(?:[^{]*[\s,])?\s*(?:QueryTool|PagedTool|CommandTool|OperationTool)(?:[\s,{].*)?$/a;
# The wire name's declaration.
my $NAME = qr/static\s+(?:let|var)\s+name\s*:\s*ToolName\s*=\s*"([a-z][a-z0-9_]*)"/a;
# Every string literal of a line.
my $LITERAL = qr/"([a-z][a-z0-9_]*)"/a;
my $TOOLS = qr{^Sources/FabricAgentAccess/Tools/[^/]+\.swift\z};
my $SCENARIOS = qr{^Tests/FabricSystemTests/AgentAccess/Tools/([A-Za-z_][A-Za-z0-9_]*)\.swift\z};

return {
    id => 'L31',
    bases => ['Sources/FabricAgentAccess/Tools'],
    whole_tree => 1,
    wants => sub {
        my ($rel, $kind) = @_;
        return $kind eq 'swift' && ($rel =~ $TOOLS || $rel =~ $SCENARIOS);
    },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $full = Lint::SwiftText::full($file);
        if ($rel =~ $TOOLS) {
            my (@tools, $wire);
            for my $index (0 .. $#$full) {
                push @tools, [$index + 1, $1] if $full->[$index] =~ $TOOL;
                $wire //= $1 if $full->[$index] =~ $NAME;
            }
            return ([]) unless @tools;
            return ([], { kind => 'tools', tools => \@tools, wire => $wire });
        }
        my ($suite) = $rel =~ $SCENARIOS;
        my (%literals, $registers);
        for my $line (@$full) {
            $literals{$1} = 1 while $line =~ /$LITERAL/g;
            $registers = 1 if $line =~ /^\s*(?:extension|struct)\s+\Q$suite\E\s*:(?:[^{]*[\s,])?\s*ToolCaseProvider(?:[\s,{].*)?$/;
        }
        return ([], { kind => 'scenario', suite => $suite, literals => \%literals, registers => $registers ? 1 : 0 });
    },
    finish => sub {
        my ($context) = @_;
        my (%scenarios, @tools);
        for my $fact (@{ $context->{facts} }) {
            my ($key, $rel, $value) = @$fact;
            if ($value->{kind} eq 'scenario') { $scenarios{ $value->{suite} } = [$rel, $value] }
            else { push @tools, [$rel, $value] }
        }
        my @findings;
        for my $entry (sort { $a->[0] cmp $b->[0] } @tools) {
            my ($rel, $value) = @$entry;
            for my $tool (@{ $value->{tools} }) {
                my ($line, $type) = @$tool;
                my $suite = "${type}ToolTests";
                my $scenario = "Tests/FabricSystemTests/AgentAccess/Tools/$suite.swift";
                my $found = $scenarios{$suite};
                if (!$found) {
                    push @findings, { text => Lint::finding('L31', $rel, $line, "tool $type has no scenario file $scenario (agent access 17.4, AA-L1)"),
                        path => $rel, symbol => $type };
                    next;
                }
                my $wire = $value->{wire};
                if (!defined $wire || !$found->[1]{literals}{$wire}) {
                    my $named = defined $wire ? "`$wire`" : 'it (the tool declares no wire name)';
                    push @findings, { text => Lint::finding('L31', $scenario, 1, "$suite never calls $named by its wire name (agent access 17.4, AA-L1)"),
                        path => $scenario, symbol => $suite };
                }
                if (!$found->[1]{registers}) {
                    push @findings, { text => Lint::finding('L31', $scenario, 1, "$suite registers no ToolCase (extension $suite: ToolCaseProvider; agent access 17.4, AA-L1)"),
                        path => $scenario, symbol => $suite };
                }
            }
        }
        return \@findings;
    },
};
