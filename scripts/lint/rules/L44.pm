# L44 Control accessibility (DESIGN.md 3.32.8; ES 1.8.9): AppKit makes a control's cell the element VoiceOver reads and
# leaves the control out of the tree, so a label, a role or a hiding set on the control itself never reaches VoiceOver:
# a symbol button keeps reading its symbol's words, a pop-up set on the control still reads "button", and a control set
# not to be an element keeps its cell in the tree. In Sources/FabricUI/ and Sources/FabricAppRole/ these calls on a
# control with a cell are findings; they go through the cell-aware helpers of ControlAccessibility.swift instead
# (`setVoiceOverLabel`, `setVoiceOverRole`, `hideFromVoiceOver`, `hideFromVoiceOver(because:)`):
#
# - `setAccessibilityLabel(`;
# - `setAccessibilityRole(`;
# - `setAccessibilityElement(false)`.
#
# A call is on a control when its receiver is one: `self` (written or not) inside the body of a class or extension of a
# control type, or a name, alone or after `self.`, that the same file declares as one (`let name = NSButton(...)`,
# `var name: NSTextField`, `name = Type(...)`, a parameter `name: NSButton`), or makes with a function that returns one
# (`let name = FormKit.label(...)` where any scanned file declares `FormKit`'s `label` returning a control, `let name =
# stateLabel(...)` where the same file declares `stateLabel` or any file declares it at its top level). A receiver typed no such way (a chain `header.close`,
# `$0`, a loop's variable) is not judged. The control types are AppKit's controls with a cell (NSButton, NSTextField, NSImageView,
# NSSlider, NSSegmentedControl, NSPopUpButton and the rest below) and every class the scanned files declare as a
# subclass of one, at any depth. AppKit's controls without a cell (a table, an outline, NSSwitch, a direct NSControl
# subclass without a cell class) are their own elements and are not checked. A call on a control's cell
# (`button.cell?.setAccessibilityLabel(`) is what the helpers do and is not one. Matched on the code view (comments gone,
# string contents blanked). Each finding's symbol is the function, initialiser or computed property it stands in, so an
# allowlist entry `path:function  # tag: reason` lifts the calls of one function. Every entry's reason starts with a tag
# (Lint::Tags):
#
# - `cell-less:` the control's class gives it no cell, so it is the element VoiceOver reads.
package Lint::Rule::L44;

use strict;
use warnings;
use Lint::SwiftText;
use Lint::Tags;

# The tags of allowlist reasons (Lint::Tags); none takes a value.
my %TAGS = map { $_ => 1 } qw(cell-less);

# The folders scanned.
my $SCANNED = qr{^Sources/(?:FabricAppRole|FabricUI)/};

# AppKit's controls whose cell is the element VoiceOver reads.
my @APPKIT = qw(NSButton NSPopUpButton NSTextField NSSecureTextField NSSearchField NSTokenField NSComboBox NSImageView
    NSSlider NSStepper NSSegmentedControl NSLevelIndicator NSPathControl NSColorWell NSDatePicker NSForm NSMatrix);

# The calls: pattern (its first group, when it matched, is the receiver; its second the method), and the helper to use.
my $CALL = qr/(?:(?<![A-Za-z0-9_.\$])(?:self\s*[?!]?\s*\.\s*)?([A-Za-z_][A-Za-z0-9_]*)\s*[?!]?\s*\.\s*|(?<![A-Za-z0-9_.]))(setAccessibilityLabel|setAccessibilityRole|setAccessibilityElement)\s*\(/a;
my %HELPER = (
    setAccessibilityLabel => 'setVoiceOverLabel',
    setAccessibilityRole => 'setVoiceOverRole',
    setAccessibilityElement => "hideFromVoiceOver() (hideFromVoiceOver(because:) for a control that shows)",
);

# A type declaration with a body: the keyword, the name, and the first type after its colon.
my $TYPE = qr/(?<![A-Za-z0-9_.@])(class|extension|struct|enum|actor)\s+(?!(?:func|var|let|subscript|init)\b)([A-Za-z_][A-Za-z0-9_]*)(?:\s*<[^{]*?>)?(?:\s*:\s*([A-Za-z_][A-Za-z0-9_.]*))?/a;

# A declaration or assignment that names a variable's type or how it is made: `let name = Type(`, `let name: Type`,
# `name = Type(`, a parameter `name: Type`, `let name = Owner.make(` and `let name = make(`. Its groups: the name, the
# declared type, the type built, and a function's owner and name.
my $DECLARED = qr/(?<![A-Za-z0-9_.])(?:(?:let|var)\s+)?([a-z_][A-Za-z0-9_]*)\s*(?::\s*([A-Z][A-Za-z0-9_]*)\s*[?!]?\s*)?(?:=\s*(?:([A-Z][A-Za-z0-9_]*)\s*(?:\.\s*init\s*)?[({]|(?:([A-Z][A-Za-z0-9_]*)\s*\.\s*)?([a-z_][A-Za-z0-9_]*)\s*\())?/a;

# A function's name, before its parameter list.
my $FUNCTION = qr/(?<![A-Za-z0-9_.])func\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?:<[^(]*?>)?\s*\(/a;

# The message tail every finding shares.
my $WHY = 'a control\'s cell is the element VoiceOver reads, so what is set on the control alone never reaches it '
    . '(DESIGN.md 3.32.8)';

return {
    id => 'L44',
    bases => ['Sources/FabricAppRole', 'Sources/FabricUI'],
    whole_tree => 1,
    lists => { allow => 1, debt => 0, folders => 0 },
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ $SCANNED },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $text = Lint::SwiftText::text($file);
        my $string = $text->{text};
        # The types this file declares with their bodies' extent, and the subclasses among them.
        my (@bodies, @classes);
        while ($string =~ /$TYPE/g) {
            my ($keyword, $name, $super, $end) = ($1, $2, $3, pos($string));
            push @classes, [$name, $super] if $keyword eq 'class' && defined $super;
            my $open = Lint::SwiftText::body_open($string, $end);
            next unless defined $open;
            push @bodies, [$open, Lint::SwiftText::matching($string, $open), $name];
        }
        my $owner = sub {
            my ($at) = @_;
            my ($inner) = sort { $b->[0] <=> $a->[0] } grep { $_->[0] < $at && $_->[1] > $at } @bodies;
            return $inner ? $inner->[2] : '';
        };
        # The functions this file declares with the type they return, by owner and name.
        my @functions;
        while ($string =~ /$FUNCTION/g) {
            my ($name, $at, $open) = ($1, $-[1], pos($string) - 1);
            my $close = Lint::SwiftText::matching($string, $open);
            next unless substr($string, $close + 1, 200) =~ /^\s*(?:async\s*)?(?:throws\s*(?:\([^)]*\)\s*)?)?->\s*([A-Z][A-Za-z0-9_]*)/a;
            push @functions, [$owner->($at), $name, $1];
        }
        # How the variables this file names are typed: a type, or `Owner.function` or `.function` for one made by a call.
        my %variables;
        while ($string =~ /$DECLARED/g) {
            my ($at, $name, $declared, $built, $from, $function) = ($-[1], $1, $2, $3, $4, $5);
            my @sources = grep { defined } ($declared, $built);
            push @sources, ($from // '') . ".$function" if defined $function;
            push @{ $variables{$name} }, [$at, \@sources] if @sources;
        }
        # The sources of the declaration of `name` nearest before `at` (a name a function declares again shadows a
        # property's), or of every one when none comes before it.
        my $typed = sub {
            my ($name, $at) = @_;
            my @before = grep { $_->[0] < $at } @{ $variables{$name} };
            my @chosen = @before ? ($before[-1]) : @{ $variables{$name} };
            return map { @{ $_->[1] } } @chosen;
        };
        my @calls;
        while ($string =~ /$CALL/g) {
            my ($at, $receiver, $method) = ($-[2], $1, $2);
            my $end = pos($string);
            if ($method eq 'setAccessibilityElement') {
                next unless substr($string, $end, 32) =~ /^\s*false\s*\)/;
            }
            my @types;
            if (!defined $receiver || $receiver eq 'self') {
                my $type = $owner->($at);
                @types = ($type) if $type ne '';
            } elsif ($receiver ne 'cell' && $variables{$receiver}) {
                @types = $typed->($receiver, $at);
            }
            next unless @types;
            push @calls, [Lint::SwiftText::line_of($text, $at), Lint::SwiftText::function_before($string, $at), $method, $receiver // 'self', \@types];
        }
        return ([], { classes => \@classes, calls => \@calls, functions => \@functions });
    },
    finish => sub {
        my ($context) = @_;
        my (%super, %returns, %own);
        my @users;
        for my $fact (@{ $context->{facts} }) {
            my ($key, $rel, $value) = @$fact;
            $super{ $_->[0] } //= $_->[1] for @{ $value->{classes} };
            for my $function (@{ $value->{functions} }) {
                my ($owner, $name, $type) = @$function;
                $returns{"$owner.$name"}{$type} = 1;
                $own{$rel}{".$name"}{$type} = 1;
            }
            push @users, [$rel, $value->{calls}] if @{ $value->{calls} };
        }
        # The types a variable's sources stand for: a type itself, the return of `Owner.function` (any file), or of a
        # `function` the same file declares or any file declares at its top level.
        my $resolve = sub {
            my ($rel, $sources) = @_;
            return map {
                my $source = $_;
                $source !~ /\./ ? ($source)
                    : $source =~ /^\./ ? (keys %{ $own{$rel}{$source} || {} }, keys %{ $returns{$source} || {} })
                    : keys %{ $returns{$source} || {} };
            } @$sources;
        };
        my %control = map { $_ => 1 } @APPKIT;
        my $grew = 1;
        while ($grew) {
            $grew = 0;
            for my $name (keys %super) {
                next if $control{$name} || !$control{ $super{$name} };
                $control{$name} = 1;
                $grew = 1;
            }
        }
        my @findings;
        for my $user (sort { $a->[0] cmp $b->[0] } @users) {
            my ($rel, $calls) = @$user;
            for my $call (@$calls) {
                my ($line, $function, $method, $receiver, $sources) = @$call;
                my ($type) = grep { $control{$_} } $resolve->($rel, $sources);
                next unless $type;
                my $call_text = $method eq 'setAccessibilityElement' ? "$method(false)" : $method;
                push @findings, {
                    path => $rel, symbol => $function,
                    text => Lint::finding('L44', $rel, $line,
                        "$call_text on the $type $receiver in $function: use $HELPER{$method}, which reaches the cell too; $WHY"),
                };
            }
        }
        my $changed = $context->{changed};
        push @findings, Lint::Tags::check($context, 'L44', \%TAGS) unless $changed && !$changed->{'scripts/allow/L44.txt'};
        return \@findings;
    },
};
