# L42 Capability subjects (PLAN W15.2; docs/TESTING.md section 3): a capability test obtains the behaviour it tests
# from the app's or the agent's shipping composition root and drives it through the command and presentation layer, so
# it never builds a component itself: a backend that is built but not wired must fail its capability test. In
# Tests/FabricCapabilityTests/ and Sources/FabricTestHarness/Capability/, a construction of a type that a production
# target of Sources/ declares is a finding:
#
# - an initialiser call, `Name(` or `Name<...>(` or `Name.init(`;
# - a static factory, `Name.open(`, `Name.start(`, `Name.launch(`, `Name.production(` and `Name.make...(`,
#   `Name.create...(`, `Name.build...(`, `Name.compose...(`.
#
# - a closure assigned to a property, `x.name = {`: a capability test that replaces a seam of what the composition
#   built (a page's `showAsk`, a surface's `choose`) skips the production code behind it, so a broken popover or panel
#   passes; the test answers such a seam through the composition's test column (`InterfaceParts`' presentation and
#   chooser) instead. Its symbol is the property's name.
#
# The types are read from every Swift file of Sources/ outside the test-side targets (Lint::SwiftText's test support,
# FabricHostKit, FabricAgentAccessFixtures and the executables FabricBench, FabricHost and FabricPlatformProbe): each
# `struct`, `enum`, `class`, `actor` and `typealias` declared there. A type the scanned files declare themselves (a
# double named like a production nested type) is theirs, not a subject. Matched on the code view (comments gone, string
# contents blanked), so a doc comment that names a call is none. Each finding's symbol is the type, so one allowlist
# entry lifts the type for the whole target: `Tests/FabricCapabilityTests/:Name  # tag: reason`. Every entry's reason
# starts with a tag (Lint::Tags):
#
# - `root:` a shipping composition root or the parts it is composed from (`AppComposition`, `AppSystem`,
#   `InterfaceParts`): what `AppRole.run()` builds, built the same way;
# - `boundary:` a value or adapter that stands where macOS answers, as the test column of `AppSystem`'s and
#   `InterfaceParts`' tables names it (a data root, the in-process signals, offscreen presentation);
# - `value:` an input or identifier with no behaviour of its own (a document the user types, a census name).
package Lint::Rule::L42;

use strict;
use warnings;
use Lint::SwiftText;
use Lint::Tags;

# The tags of allowlist reasons (Lint::Tags); none takes a value.
my %TAGS = map { $_ => 1 } qw(root boundary value);

# The folders whose constructions are checked.
my $SCANNED = qr{^(?:Tests/FabricCapabilityTests/|Sources/FabricTestHarness/Capability/)};

# The source targets that are not production: the test support of Lint::SwiftText and the test-side targets beside it.
my %TEST_SIDE = map { $_ => 1 } (@Lint::SwiftText::TEST_SUPPORT_TARGETS,
    qw(FabricHostKit FabricAgentAccessFixtures FabricBench FabricHost FabricPlatformProbe));

# A type declaration; its group is the name.
my $DECLARED = qr/(?<![A-Za-z0-9_.@])(?:struct|enum|class|actor|typealias)\s+([A-Z][A-Za-z0-9_]*)/a;

# An initialiser call: the type, optional generic arguments, then `(` or `.init(`.
my $INIT = qr/(?<![A-Za-z0-9_.@#])([A-Z][A-Za-z0-9_]*)(?:<[^()\n]*?>)?\s*(?:\.\s*init\s*)?\(/a;

# A static factory call: the type, optional generic arguments, `.` and a factory name, then `(`.
my $FACTORY = qr/(?<![A-Za-z0-9_.@#])([A-Z][A-Za-z0-9_]*)(?:<[^()\n]*?>)?\s*\.\s*(?:open|start|launch|production|make[A-Za-z0-9_]*|create[A-Za-z0-9_]*|build[A-Za-z0-9_]*|compose[A-Za-z0-9_]*)\s*\(/a;

# A closure assigned to a property: the property's name, `=` (not `==`) and an opening brace.
my $REPLACES = qr/\.\s*([a-z][A-Za-z0-9_]*)\s*=(?!=)\s*\{/a;

# The message tail of a replaced closure.
my $REPLACED_WHY = 'a capability test answers a seam through the composition\'s test column (InterfaceParts\' presentation, chooser '
    . 'and prompts), never by replacing the closure the composition set, which skips the production code behind it; list the '
    . 'property in scripts/allow/L42.txt only when it stands where macOS answers (PLAN W15.2)';

# The message tail every finding shares.
my $WHY = 'a capability test obtains what it tests from the shipping composition root and drives it through its window or '
    . 'commands; list the type in scripts/allow/L42.txt as root:, boundary: or value: only when it is none of its subjects (PLAN W15.2)';

return {
    id => 'L42',
    bases => ['Sources'],
    whole_tree => 1,
    lists => { allow => 1, debt => 0, folders => 1 },
    wants => sub {
        my ($rel, $kind) = @_;
        return 0 unless $kind eq 'swift';
        return 1 if $rel =~ $SCANNED;
        return $rel =~ m{^Sources/([^/]+)/} && !$TEST_SIDE{$1} ? 1 : 0;
    },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $text = Lint::SwiftText::text($file);
        my $string = $text->{text};
        my %names;
        $names{$1} = 1 while $string =~ /$DECLARED/g;
        if ($rel !~ $SCANNED) {
            return ([], { kind => 'declares', names => [sort keys %names] });
        }
        my %seen;
        my @constructions;
        for my $pattern ($INIT, $FACTORY) {
            while ($string =~ /$pattern/g) {
                my ($at, $name) = ($-[1], $1);
                next if substr($string, 0, $at) =~ /(?<![A-Za-z0-9_])(?:func|init|struct|enum|class|actor|case)\s+$/;
                next if $seen{$at}++;
                push @constructions, [$at, Lint::SwiftText::line_of($text, $at), $name];
            }
        }
        @constructions = map { [$_->[1], $_->[2]] } sort { $a->[0] <=> $b->[0] } @constructions;
        my @replacements;
        while ($string =~ /$REPLACES/g) {
            push @replacements, [Lint::SwiftText::line_of($text, $-[1]), $1];
        }
        return ([], { kind => 'constructs', own => [sort keys %names], constructions => \@constructions, replacements => \@replacements });
    },
    finish => sub {
        my ($context) = @_;
        my (%declared, %own, @users);
        for my $fact (@{ $context->{facts} }) {
            my ($key, $rel, $value) = @$fact;
            if ($value->{kind} eq 'declares') {
                $declared{$_} //= $rel for @{ $value->{names} };
            } else {
                $own{$_} = 1 for @{ $value->{own} };
                push @users, [$rel, $value->{constructions}, $value->{replacements} // []];
            }
        }
        my @findings;
        for my $user (sort { $a->[0] cmp $b->[0] } @users) {
            my ($rel, $constructions, $replacements) = @$user;
            for my $replacement (@$replacements) {
                my ($line, $name) = @$replacement;
                push @findings, {
                    text => Lint::finding('L42', $rel, $line, "$name is replaced here by a closure of the test; $REPLACED_WHY"),
                    path => $rel, symbol => $name,
                };
            }
            for my $construction (@$constructions) {
                my ($line, $name) = @$construction;
                next unless $declared{$name} && !$own{$name};
                my ($target) = $declared{$name} =~ m{^Sources/([^/]+)/};
                push @findings, {
                    text => Lint::finding('L42', $rel, $line, "$name is $target\'s, built here by the test instead of by the composition; $WHY"),
                    path => $rel, symbol => $name,
                };
            }
        }
        my $changed = $context->{changed};
        push @findings, Lint::Tags::check($context, 'L42', \%TAGS) unless $changed && !$changed->{'scripts/allow/L42.txt'};
        return \@findings;
    },
};
