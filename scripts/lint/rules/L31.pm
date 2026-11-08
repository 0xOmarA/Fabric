# L31 Scenarios (BB 1.7; agent access 17.4, 20.1 as AA-L1; CR-W12-110): every tool of the production catalog has its
# scenario file. For each `enum` or `struct` in Sources/FabricAgentAccess/Tools/*.swift that conforms to QueryTool,
# PagedTool, CommandTool or OperationTool (the declarations scripts/generate-catalog-index.sh lists, so every one is
# in the catalog, L38), `Tests/FabricSystemTests/AgentAccess/Tools/<Type>ToolTests.swift` exists, names the tool's
# wire name (its `static let name: ToolName = "..."`) in a string literal, which is how a test calls it, and registers
# its `ToolCase` (`extension <Type>ToolTests: ToolCaseProvider` or `struct <Type>ToolTests: ToolCaseProvider`), the
# only test data the generic tests need from it. A tool's wire name is the one declared directly in its own body or in
# an extension of it, never in a nested type, so in a file that declares several tools each scenario file is checked
# against its own tool's name. A tool's file and its scenario file are matched by type name, so the rule sees the
# whole tree whichever files changed.
package Lint::Rule::L31;

use strict;
use warnings;

# A tool declaration at the start of a line, as the catalog generator matches it.
my $TOOL = qr/^\s*(?:package |public |internal )?(?:enum|struct)\s+([A-Za-z_][A-Za-z0-9_]*)\s*:(?:[^{]*[\s,])?\s*(?:QueryTool|PagedTool|CommandTool|OperationTool)(?:[\s,{].*)?$/a;
# The wire name's declaration.
my $NAME = qr/static\s+(?:let|var)\s+name\s*:\s*ToolName\s*=\s*"([a-z][a-z0-9_]*)"/a;
# The head of the wire name's declaration in the code view, where the literal's contents are blanked.
my $NAME_HEAD = qr/static\s+(?:let|var)\s+name\s*:\s*ToolName\s*=/a;
# A type or extension, whose body may declare a tool's wire name.
my $SCOPE = qr/(?<![A-Za-z0-9_.])(?:struct|enum|class|actor|extension)\s+([A-Za-z_][A-Za-z0-9_]*)/a;
# Every string literal of a line.
my $LITERAL = qr/"([a-z][a-z0-9_]*)"/a;
my $TOOLS = qr{^Sources/FabricAgentAccess/Tools/[^/]+\.swift\z};
my $SCENARIOS = qr{^Tests/FabricSystemTests/AgentAccess/Tools/([A-Za-z_][A-Za-z0-9_]*)\.swift\z};

# wire_names($file, $full): each type's wire name, keyed by the type, from the first `static let name: ToolName`
# whose innermost enclosing body is that type's own or an extension's of it.
sub wire_names {
    my ($file, $full) = @_;
    my $text = Lint::SwiftText::text($file);
    my $string = $text->{text};
    my @scopes;
    while ($string =~ /$SCOPE/g) {
        my ($type, $after) = ($1, pos($string));
        my $open = Lint::SwiftText::body_open($string, $after);
        push @scopes, [$type, $open, Lint::SwiftText::matching($string, $open)] if defined $open;
        pos($string) = $after;
    }
    my $code = Lint::SwiftText::code($file);
    my %wires;
    for my $index (0 .. $#$full) {
        next unless $full->[$index] =~ $NAME;
        my $wire = $1;
        next unless $code->[$index] =~ $NAME_HEAD;
        my $offset = $text->{starts}[$index] + $-[0];
        my $owner;
        for my $scope (@scopes) {
            next unless $scope->[1] < $offset && $offset < $scope->[2];
            $owner = $scope if !$owner || $scope->[1] > $owner->[1];
        }
        $wires{ $owner->[0] } //= $wire if $owner;
    }
    return \%wires;
}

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
            my @tools;
            for my $index (0 .. $#$full) {
                push @tools, [$index + 1, $1] if $full->[$index] =~ $TOOL;
            }
            return ([]) unless @tools;
            my $wires = wire_names($file, $full);
            $_->[2] = $wires->{ $_->[1] } for @tools;
            return ([], { kind => 'tools', tools => \@tools });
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
                my $wire = $tool->[2];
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
