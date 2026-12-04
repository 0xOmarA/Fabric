# L52 Component registry: every view type of FabricComponents, FabricUI and FabricAppRole is listed in
# scripts/component-registry.txt, so a second implementation of a component that already has one cannot be added
# unnoticed. A view type is a class whose superclass chain, through the classes of those modules, reaches an AppKit
# view, control, cell, view controller, window or Core Animation layer, or a struct that conforms to SwiftUI's View.
# Each registry line is `Name kind`, where kind is:
#   kit:<component>  the one implementation of a component (`kit:icon-button`); at most one type per component
#   part:<Owner>     a piece of the listed type Owner, used only inside it
#   surface          a screen, pane or sheet composition, not reused as a component
#   legacy           listed when the registry was made; the cleanup classifies or retires it
# Findings: a view type the registry does not list; a listed type no file declares; an unknown kind; a component with
# two kit types; a part whose owner is not listed; more legacy lines than the cap on the `legacy-cap:` line. A new
# type is never legacy: the cap only goes down. A whole-tree rule, so --changed still reads every declaration.
package Lint::Rule::L52;

use strict;
use warnings;

my $REGISTRY = 'scripts/component-registry.txt';
my %APPKIT = map { $_ => 1 } qw(
    NSView NSControl NSButton NSTextField NSImageView NSStackView NSScrollView NSClipView NSTableView NSOutlineView
    NSTableRowView NSTableCellView NSCollectionView NSCollectionViewItem NSVisualEffectView NSTextView
    NSSegmentedControl NSPopUpButton NSSearchField NSSecureTextField NSSlider NSSwitch NSBox NSSplitView NSScroller
    NSProgressIndicator NSComboBox NSTokenField NSDatePicker NSColorWell NSLevelIndicator NSPathControl NSRulerView
    NSCell NSActionCell NSButtonCell NSTextFieldCell NSImageCell NSSearchFieldCell NSPopUpButtonCell NSSegmentedCell
    NSWindow NSPanel NSViewController NSSplitViewController NSTabViewController NSPageController NSTitlebarAccessoryViewController
    NSHostingView NSHostingController CALayer CAShapeLayer CATextLayer CAGradientLayer CAReplicatorLayer
);
my $MODULES = qr{^Sources/(?:FabricComponents|FabricUI|FabricAppRole)/};
my $CLASS = qr/\bclass[ \t]+([A-Z][A-Za-z0-9_]*)(?:<[^>]*>)?[ \t]*:[ \t]*([A-Z][A-Za-z0-9_.]*)/a;
my $STRUCT = qr/\bstruct[ \t]+([A-Z][A-Za-z0-9_]*)(?:<[^>]*>)?[ \t]*:[ \t]*([^{]*)/a;

return {
    id => 'L52',
    bases => ['Sources'],
    whole_tree => 1,
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ $MODULES },
    scan => sub {
        my ($file) = @_;
        my @declared;
        my $lines = $file->code;
        for my $index (0 .. $#$lines) {
            my $line = $lines->[$index];
            while ($line =~ /$CLASS/g) {
                push @declared, { name => $1, super => $2, view => 0, line => $index + 1 };
            }
            if ($line =~ $STRUCT) {
                my ($name, $conformances) = ($1, $2);
                my $view = grep { $_ eq 'View' || $_ eq 'SwiftUI.View' } map { s/^\s+|\s+$//gr } split /,/, $conformances;
                push @declared, { name => $name, super => '', view => 1, line => $index + 1 } if $view;
            }
        }
        return ([], @declared ? { rel => $file->rel, declared => \@declared } : undef);
    },
    finish => sub {
        my ($context) = @_;
        my (%super, %where, %swiftui);
        for my $entry (@{ $context->{facts} }) {
            my $fact = $entry->[2];
            for my $declared (@{ $fact->{declared} }) {
                my $name = $declared->{name};
                next if exists $where{$name};
                $where{$name} = [$fact->{rel}, $declared->{line}];
                if ($declared->{view}) { $swiftui{$name} = 1 } else { $super{$name} = $declared->{super} }
            }
        }
        my %views = %swiftui;
        for my $name (keys %super) {
            my ($type, $steps) = ($name, 0);
            while (exists $super{$type} && !$APPKIT{$type} && $steps++ < 40) { $type = $super{$type} }
            $views{$name} = 1 if $APPKIT{$type} && !$APPKIT{$name};
        }
        my $text = Lint::slurp("$context->{root}/$REGISTRY");
        my @findings;
        my $key = 0;
        unless (defined $text) {
            return [{ key => $key++, text => Lint::finding('L52', $REGISTRY, 1, 'the component registry is missing') }];
        }
        my (%listed, %kits, $cap, @legacy);
        my $number = 0;
        for my $line (split /\n/, $text) {
            $number++;
            if ($line =~ /^#\s*legacy-cap:\s*(\d+)/) { $cap = $1; next }
            $line =~ s/#.*//;
            my ($name, $kind, $extra) = split ' ', $line;
            next unless defined $name;
            if (!defined $kind || defined $extra) {
                push @findings, { key => $key++, text => Lint::finding('L52', $REGISTRY, $number, "expected `Name kind`, found `$line`") };
                next;
            }
            if ($listed{$name}) {
                push @findings, { key => $key++, text => Lint::finding('L52', $REGISTRY, $number, "$name is listed twice") };
                next;
            }
            $listed{$name} = [$kind, $number];
            if ($kind =~ /^kit:([a-z0-9-]+)\z/) {
                my $component = $1;
                if (my $first = $kits{$component}) {
                    push @findings, { key => $key++, text => Lint::finding('L52', $REGISTRY, $number,
                        "$name is a second kit type for $component, which $first already implements: extend $first or make $name its part") };
                } else {
                    $kits{$component} = $name;
                }
            } elsif ($kind eq 'legacy') {
                push @legacy, $number;
            } elsif ($kind ne 'surface' && $kind !~ /^part:[A-Z][A-Za-z0-9_]*\z/) {
                push @findings, { key => $key++, text => Lint::finding('L52', $REGISTRY, $number,
                    "$name has the unknown kind `$kind` (kit:<component>, part:<Owner>, surface or legacy)") };
            }
        }
        for my $name (sort keys %listed) {
            my ($kind, $line) = @{ $listed{$name} };
            if (!$views{$name}) {
                push @findings, { key => $key++, text => Lint::finding('L52', $REGISTRY, $line,
                    "$name is listed but no file of FabricComponents, FabricUI or FabricAppRole declares it as a view type") };
            }
            if ($kind =~ /^part:(.+)\z/ && !$listed{$1}) {
                push @findings, { key => $key++, text => Lint::finding('L52', $REGISTRY, $line, "$name is a part of $1, which is not listed") };
            }
        }
        for my $name (sort keys %views) {
            next if $listed{$name};
            my ($rel, $line) = @{ $where{$name} };
            push @findings, { key => $key++, text => Lint::finding('L52', $rel, $line,
                "$name is a view type missing from $REGISTRY: list it as the kit type of a new component, a part of the kit type it belongs to, or a surface, after checking the registry's kit types for one that already does this job") };
        }
        if (!defined $cap) {
            push @findings, { key => $key++, text => Lint::finding('L52', $REGISTRY, 1, 'the registry has no `# legacy-cap: N` line') };
        } elsif (@legacy > $cap) {
            push @findings, { key => $key++, text => Lint::finding('L52', $REGISTRY, $legacy[-1],
                scalar(@legacy) . " legacy lines, more than the cap of $cap: a new type is never legacy") };
        }
        return \@findings;
    },
};
