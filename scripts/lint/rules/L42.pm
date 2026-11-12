# L42 Capability subjects (PLAN W15.2; docs/TESTING.md section 3): a capability test obtains the behaviour it tests
# from the app's or the agent's shipping composition root and drives it through the command and presentation layer, so
# it never builds a component itself: a backend that is built but not wired must fail its capability test. In
# Tests/FabricCapabilityTests/ and Sources/FabricTestHarness/Capability/, a construction of a type that a production
# target of Sources/ declares is a finding:
#
# - an initialiser call, `Name(` or `Name<...>(` or `Name.init(`;
# - a static factory, `Name.open(`, `Name.start(`, `Name.launch(`, `Name.production(` and `Name.make...(`,
#   `Name.create...(`, `Name.build...(`, `Name.compose...(`;
# - either of them through a qualified name, `FabricSync.SendEngine(` or `FabricSync.SendEngine.open(` (a production
#   module), or a production type's nested type, `JSONObject.Member(`, which the finding names `JSONObject.Member`;
# - an implicit member with a declared type, `let engine: SendEngine = .init(` or `= .open(` (any factory above), a
#   parameter's default value included;
# - any of them through a typealias the scanned files declare (`typealias Uploader = FabricCore.Uploader`), or one a
#   followed helper target declares (`package typealias Engine = SendEngine` in FabricTestDoubles), named by the
#   production type it stands for;
# - a closure assigned to a property, `x.name = {`: a capability test that replaces a seam of what the composition
#   built (a page's `showAsk`, a surface's `choose`) skips the production code behind it, so a broken popover or panel
#   passes; the test answers such a seam through the composition's test column (`InterfaceParts`' presentation and
#   chooser) instead. Its symbol is the property's name.
#
# The types are read from every Swift file of Sources/ outside the test-side targets (Lint::SwiftText's test support,
# FabricHostKit, FabricAgentAccessFixtures and the executables FabricBench, FabricHost and FabricPlatformProbe): each
# `struct`, `enum`, `class`, `actor` and `typealias` declared there. A type the scanned files declare themselves as a
# `struct`, `enum`, `class` or `actor` (a double named like a production nested type) is theirs, not a subject, and so
# is a generic parameter in the file that declares it; their own typealias of a production type is that type. A name
# that no production target declares and the scope neither declares nor aliases is looked up among the typealiases of
# every followed target (below), whether or not the file links it, and one that stands for a production type is that
# type; a name qualified by a test-side target (`FabricTestDoubles.Engine`) is that target's own type unless that
# target or the scope aliases it.
#
# Helpers: a capability test reaches code of the test-support libraries it links (every test-side target but the
# executables: FabricTestHarness outside Capability/, FabricTestDoubles, FabricTestStore, FabricHostKit and the rest), so
# the rule follows it there. Each file of those targets is cut into its top-level declarations (a type, an extension, a
# function, a global), each named by its name (an extension by the type it extends). A declaration is reached when a
# scanned file names it, or a reached declaration does; a construction in a reached declaration is a finding at the
# helper's own line, judged against the types that helper's target declares itself and the typealiases above, and its
# text names the scanned file that reached it and the name it reached it through. Reaching is by name, so it
# over-approximates (an extension of a type the tests name is reached whether or not they call it), never under. What
# it cannot see is code reached without a name: a helper method called on a value whose type no reached code names,
# and a type built through a metatype value (`kind.init(`).
#
# Matched on the code view (comments gone, string contents blanked), so a doc comment that names a call is none. Each
# finding's symbol is the type, so one allowlist entry lifts the type for a whole folder:
# `Tests/FabricCapabilityTests/:Name  # tag: reason`, or the helper target's folder for a helper's construction
# (`Sources/FabricTestDoubles/:Name`). Every entry's reason starts with a tag (Lint::Tags):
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

# The executables among the test-side targets: no test target links them.
my %EXECUTABLES = map { $_ => 1 } qw(FabricBench FabricHost FabricPlatformProbe FabricTestDriver);

# The source targets that are not production: the test support of Lint::SwiftText and the test-side targets beside it.
my %TEST_SIDE = map { $_ => 1 } (@Lint::SwiftText::TEST_SUPPORT_TARGETS,
    qw(FabricHostKit FabricAgentAccessFixtures FabricBench FabricHost FabricPlatformProbe));

# The test-support libraries the rule follows the capability tests into.
my %FOLLOWED = map { $_ => 1 } grep { !$EXECUTABLES{$_} } keys %TEST_SIDE;

# A qualifier: type or module names, each followed by a dot.
my $CHAIN = qr/(?:[A-Z][A-Za-z0-9_]*\s*\.\s*)*/a;

# The static factories a construction calls.
my $FACTORY_NAME = qr/(?:open|start|launch|production|make[A-Za-z0-9_]*|create[A-Za-z0-9_]*|build[A-Za-z0-9_]*|compose[A-Za-z0-9_]*)/a;

# A production type declaration; its group is the name.
my $DECLARED = qr/(?<![A-Za-z0-9_.@])(?:struct|enum|class|actor|typealias)\s+([A-Z][A-Za-z0-9_]*)/a;

# A type the scanned files or a helper target declare themselves; its group is the name.
my $OWN = qr/(?<![A-Za-z0-9_.@])(?:struct|enum|class|actor)\s+([A-Z][A-Za-z0-9_]*)/a;

# A typealias: its name, the qualifier of what it stands for and that type's name.
my $ALIAS = qr/(?<![A-Za-z0-9_.@])typealias\s+([A-Z][A-Za-z0-9_]*)\s*(?:<[^=\n]*?>)?\s*=\s*($CHAIN)([A-Z][A-Za-z0-9_]*)/a;

# A generic parameter clause of a declaration; its group is the clause's inside (one level of nested angle brackets).
my $GENERICS = qr/(?<![A-Za-z0-9_.@])(?:func\s+[A-Za-z_][A-Za-z0-9_]*|init[?!]?|subscript|(?:struct|class|enum|actor|typealias)\s+[A-Z][A-Za-z0-9_]*)\s*<((?:[^<>]|<[^<>]*>)*)>/a;

# An initialiser call: the qualifier, the type, optional generic arguments, then `(` or `.init(`.
my $INIT = qr/(?<![A-Za-z0-9_.@#])($CHAIN)([A-Z][A-Za-z0-9_]*)(?:<[^()\n]*?>)?\s*(?:\.\s*init\s*)?\(/a;

# A static factory call: the qualifier, the type, optional generic arguments, `.` and a factory name, then `(`.
my $FACTORY = qr/(?<![A-Za-z0-9_.@#])($CHAIN)([A-Z][A-Za-z0-9_]*)(?:<[^()\n]*?>)?\s*\.\s*$FACTORY_NAME\s*\(/a;

# An implicit member with a declared type: `: Type = .init(` or `: Type = .open(`, the type optional or not.
my $IMPLICIT = qr/:\s*($CHAIN)([A-Z][A-Za-z0-9_]*)(?:<[^()\n=]*?>)?\s*[?!]?\s*=\s*\.\s*(?:init|$FACTORY_NAME)\s*\(/a;

# The keywords before a name that make it a declaration, not a call.
my $DECLARING = qr/(?<![A-Za-z0-9_])(?:func|init|struct|enum|class|actor|case)\s+$/;

# A top-level declaration of a helper file: its keyword, its qualifier and its name.
my $TOP = qr/(?<![A-Za-z0-9_.@])(struct|enum|class|actor|extension|protocol|typealias|func|let|var)\s+((?:[A-Za-z_][A-Za-z0-9_]*\s*\.\s*)*)([A-Za-z_][A-Za-z0-9_]*)/a;

# A name the code uses.
my $IDENTIFIER = qr/(?<![A-Za-z0-9_])([A-Za-z_][A-Za-z0-9_]*)/a;

# A closure assigned to a property: the property's name, `=` (not `==`) and an opening brace.
my $REPLACES = qr/\.\s*([a-z][A-Za-z0-9_]*)\s*=(?!=)\s*\{/a;

# The message tail of a replaced closure.
my $REPLACED_WHY = 'a capability test answers a seam through the composition\'s test column (InterfaceParts\' presentation, chooser '
    . 'and prompts), never by replacing the closure the composition set, which skips the production code behind it; list the '
    . 'property in scripts/allow/L42.txt only when it stands where macOS answers (PLAN W15.2)';

# The message tail every finding shares.
my $WHY = 'a capability test obtains what it tests from the shipping composition root and drives it through its window or '
    . 'commands; list the type in scripts/allow/L42.txt as root:, boundary: or value: only when it is none of its subjects (PLAN W15.2)';

# constructions($string): the constructions of a code view, by offset: [offset, name, [qualifier names]].
sub constructions {
    my ($string) = @_;
    my (%seen, @found);
    for my $pattern ([$INIT, 1], [$FACTORY, 1], [$IMPLICIT, 0]) {
        my ($regex, $called) = @$pattern;
        while ($string =~ /$regex/g) {
            my ($start, $chain, $name, $at) = ($-[0], $1, $2, $-[2]);
            if ($called) {
                my $from = $start > 64 ? $start - 64 : 0;
                next if substr($string, $from, $start - $from) =~ $DECLARING;
            }
            next if $seen{$at}++;
            push @found, [$at, $name, [$chain =~ /([A-Z][A-Za-z0-9_]*)/ga]];
        }
    }
    return sort { $a->[0] <=> $b->[0] } @found;
}

# generics($string): the generic parameters a code view's declarations name, as a set: a construction of one of them
# in the same file builds whatever type the caller gave, never the production type of that name.
sub generics {
    my ($string) = @_;
    my %names;
    while ($string =~ /$GENERICS/g) {
        my $clause = $1;
        $clause =~ s/<[^<>]*>//g;
        for my $parameter (split /,/, $clause) {
            $names{$1} = 1 if $parameter =~ /^\s*(?:each\s+)?([A-Z][A-Za-z0-9_]*)/a;
        }
    }
    return \%names;
}

# declarations($string): what a code view declares for itself: { own => [names], aliases => [[name, [qualifier], base]] }.
sub declarations {
    my ($string) = @_;
    my %own;
    $own{$1} = 1 while $string =~ /$OWN/g;
    my @aliases;
    while ($string =~ /$ALIAS/g) {
        push @aliases, [$1, [$2 =~ /([A-Z][A-Za-z0-9_]*)/ga], $3];
    }
    return { own => [sort keys %own], aliases => \@aliases };
}

# chunks($string): a helper file's top-level declarations, in order, as [start, keyword, name].
sub chunks {
    my ($string) = @_;
    my @starts;
    my $depth = 0;
    while ($string =~ /([{}])|$TOP/g) {
        if (defined $1) {
            $depth += $1 eq '{' ? 1 : -1;
            next;
        }
        push @starts, [$-[0], $2, $4] if $depth == 0;
    }
    return @starts;
}

# subject($name, $qualifier, $scope, $world): the production type a construction of `name` through `qualifier` builds in
# a scope ({ own, aliases } of the scanned folders or of a helper target), as [symbol, declaring type], or undef when it
# builds none. A nested type built through its production outer type is named `Outer.Name`, declared where `Outer` is.
# A name no production target declares, that the scope neither declares nor aliases, resolves through the typealiases
# of the followed targets (`$world->{linked}`), each in its own target's scope; one qualified by a test-side target
# resolves only through that target's typealiases or the scope's own.
sub subject {
    my ($name, $qualifier, $scope, $world, $depth) = @_;
    $depth //= 0;
    return undef if $depth > 8;
    my @qualifier = @$qualifier;
    if (@qualifier) {
        return $world->{declared}{$name} ? [$name, $name] : undef if $world->{modules}{ $qualifier[0] };
        if ($TEST_SIDE{ $qualifier[0] }) {
            my $target = $world->{helpers}{ $qualifier[0] } // {};
            return undef if $target->{own}{$name};
            return subject($name, [], $target, $world, $depth + 1) if $target->{aliases}{$name};
            return subject($name, [], $scope, $world, $depth + 1) if !$scope->{own}{$name} && $scope->{aliases}{$name};
            return undef;
        }
    }
    if (!$scope->{own}{$name} && (my $alias = $scope->{aliases}{$name})) {
        return subject($alias->[1], $alias->[0], $scope, $world, $depth + 1);
    }
    if (!$world->{declared}{$name}) {
        return undef if $scope->{own}{$name};
        for my $linked (@{ $world->{linked}{$name} || [] }) {
            my ($target, $alias) = @$linked;
            my $found = subject($alias->[1], $alias->[0], $world->{helpers}{$target}, $world, $depth + 1);
            return $found if $found;
        }
        return undef;
    }
    my $outer = $qualifier[-1];
    return ["$outer.$name", $outer] if defined $outer && $world->{declared}{$outer} && !$scope->{own}{$outer};
    return $scope->{own}{$name} ? undef : [$name, $name];
}

# add_scope($scope, $declarations): adds a file's own names and typealiases to a scope.
sub add_scope {
    my ($scope, $declarations) = @_;
    $scope->{own}{$_} = 1 for @{ $declarations->{own} };
    for my $alias (@{ $declarations->{aliases} }) {
        $scope->{aliases}{ $alias->[0] } //= [$alias->[1], $alias->[2]];
    }
}

return {
    id => 'L42',
    bases => ['Sources'],
    whole_tree => 1,
    lists => { allow => 1, debt => 0, folders => 1 },
    wants => sub {
        my ($rel, $kind) = @_;
        return 0 unless $kind eq 'swift';
        return 1 if $rel =~ $SCANNED;
        return 0 unless $rel =~ m{^Sources/([^/]+)/};
        return !$TEST_SIDE{$1} || $FOLLOWED{$1} ? 1 : 0;
    },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $text = Lint::SwiftText::text($file);
        my $string = $text->{text};
        my ($target) = $rel =~ m{^Sources/([^/]+)/};
        if ($rel !~ $SCANNED && !$FOLLOWED{$target}) {
            my %names;
            $names{$1} = 1 while $string =~ /$DECLARED/g;
            return ([], { kind => 'declares', names => [sort keys %names] });
        }
        my $generics = generics($string);
        my @constructions = map { [Lint::SwiftText::line_of($text, $_->[0]), $_->[1], $_->[2], $_->[0]] }
            grep { !(@{ $_->[2] } == 0 && $generics->{ $_->[1] }) } constructions($string);
        my $declarations = declarations($string);
        if ($rel =~ $SCANNED) {
            my %refs;
            $refs{$1} = 1 while $string =~ /$IDENTIFIER/g;
            my @replacements;
            while ($string =~ /$REPLACES/g) {
                push @replacements, [Lint::SwiftText::line_of($text, $-[1]), $1];
            }
            return ([], {
                kind => 'constructs', declarations => $declarations,
                constructions => [map { [@$_[0 .. 2]] } @constructions], replacements => \@replacements, refs => [sort keys %refs],
            });
        }
        my @starts = chunks($string);
        my @chunks = map { { keyword => $_->[1], name => $_->[2], constructions => [], refs => {} } } @starts;
        my $index = sub {
            my ($at) = @_;
            my ($low, $high) = (0, $#starts);
            return -1 if !@starts || $at < $starts[0][0];
            while ($low < $high) {
                my $middle = int(($low + $high + 1) / 2);
                if ($starts[$middle][0] <= $at) { $low = $middle } else { $high = $middle - 1 }
            }
            return $low;
        };
        for my $construction (@constructions) {
            my $chunk = $index->($construction->[3]);
            push @{ $chunks[$chunk]{constructions} }, [@$construction[0 .. 2]] if $chunk >= 0;
        }
        while ($string =~ /$IDENTIFIER/g) {
            my $chunk = $index->($-[1]);
            $chunks[$chunk]{refs}{$1} = 1 if $chunk >= 0;
        }
        $_->{refs} = [sort keys %{ $_->{refs} }] for @chunks;
        return ([], { kind => 'helper', target => $target, declarations => $declarations, chunks => \@chunks });
    },
    finish => sub {
        my ($context) = @_;
        my (%world, %scanned, %helpers, @users, @pieces, %by_name);
        for my $fact (@{ $context->{facts} }) {
            my ($key, $rel, $value) = @$fact;
            if ($value->{kind} eq 'declares') {
                $world{declared}{$_} //= $rel for @{ $value->{names} };
                $world{modules}{$1} = 1 if $rel =~ m{^Sources/([^/]+)/};
            } elsif ($value->{kind} eq 'constructs') {
                add_scope(\%scanned, $value->{declarations});
                push @users, [$rel, $value];
            } else {
                add_scope($helpers{ $value->{target} } //= {}, $value->{declarations});
                for my $chunk (@{ $value->{chunks} }) {
                    push @pieces, { rel => $rel, target => $value->{target}, chunk => $chunk };
                    push @{ $by_name{ $chunk->{name} } }, $#pieces;
                }
            }
        }
        $world{helpers} = \%helpers;
        for my $target (sort keys %helpers) {
            for my $alias (sort keys %{ $helpers{$target}{aliases} || {} }) {
                push @{ $world{linked}{$alias} }, [$target, $helpers{$target}{aliases}{$alias}];
            }
        }
        my $owner = sub {
            my ($declaring) = @_;
            my ($target) = $world{declared}{$declaring} =~ m{^Sources/([^/]+)/};
            return $target;
        };
        my @findings;
        my (%reached, @queue);
        for my $user (sort { $a->[0] cmp $b->[0] } @users) {
            my ($rel, $value) = @$user;
            for my $replacement (@{ $value->{replacements} || [] }) {
                my ($line, $name) = @$replacement;
                push @findings, [$rel, $line, $name, "$name is replaced here by a closure of the test; $REPLACED_WHY"];
            }
            for my $construction (@{ $value->{constructions} }) {
                my ($line, $name, $qualifier) = @$construction;
                my ($subject, $declaring) = @{ subject($name, $qualifier, \%scanned, \%world) // next };
                my $target = $owner->($declaring);
                push @findings, [$rel, $line, $subject, "$subject is $target\'s, built here by the test instead of by the composition; $WHY"];
            }
            for my $name (@{ $value->{refs} }) {
                for my $piece (@{ $by_name{$name} || [] }) {
                    next if $reached{$piece};
                    $reached{$piece} = [$rel, $name];
                    push @queue, $piece;
                }
            }
        }
        while (defined(my $piece = shift @queue)) {
            for my $name (@{ $pieces[$piece]{chunk}{refs} }) {
                for my $next (@{ $by_name{$name} || [] }) {
                    next if $reached{$next};
                    $reached{$next} = $reached{$piece};
                    push @queue, $next;
                }
            }
        }
        for my $piece (sort { $a <=> $b } keys %reached) {
            my ($rel, $helper, $chunk) = @{ $pieces[$piece] }{qw(rel target chunk)};
            my ($from, $through) = @{ $reached{$piece} };
            for my $construction (@{ $chunk->{constructions} }) {
                my ($line, $name, $qualifier) = @$construction;
                my ($subject, $declaring) = @{ subject($name, $qualifier, $helpers{$helper}, \%world) // next };
                my $target = $owner->($declaring);
                push @findings, [$rel, $line, $subject,
                    "$subject is $target\'s, built here by $chunk->{keyword} $chunk->{name} of $helper, which $from reaches through $through, "
                        . "instead of by the composition; $WHY"];
            }
        }
        my @sorted = map {
            { text => Lint::finding('L42', $_->[0], $_->[1], $_->[3]), path => $_->[0], symbol => $_->[2] }
        } sort { $a->[0] cmp $b->[0] || $a->[1] <=> $b->[1] || $a->[2] cmp $b->[2] } @findings;
        my $changed = $context->{changed};
        push @sorted, Lint::Tags::check($context, 'L42', \%TAGS) unless $changed && !$changed->{'scripts/allow/L42.txt'};
        return \@sorted;
    },
};
