# L40 Account presentations (BB 1.7; DESIGN.md 3.19): whatever the window shows or asks for an account goes when that
# account leaves, so every window, sheet, popover, alert and question of an account is shown through the account's
# `AccountUIScope` (Sources/FabricAppRole/Window/AccountUIScope.swift), which registers it and closes it at the
# departure, and refuses it once the account left. In Sources/FabricAppRole/ and Sources/FabricUI/ these calls are
# findings outside the functions scripts/allow/L40.txt lists:
#
# - ordering a window or panel on screen: `orderFront(` (SurfacePresentation's included), `orderFrontRegardless(`,
#   `makeKeyAndOrderFront(`, `orderWindow(`, and `showWindow(` (a declaration that overrides it is not a call);
# - a sheet or modal session: `beginSheet(`, `beginSheetModal(`, `beginCriticalSheet(`, `runModal(`, and a view
#   controller's `presentAsSheet(`, `presentAsModalWindow(` and `present(_:asPopoverRelativeTo:...)`;
# - a popover: `show(relativeTo:...)`;
# - a SwiftUI presentation: `.sheet(`, `.alert(`, `.popover(`, `.confirmationDialog(`, `.fileImporter(`,
#   `.fileExporter(`, `.fullScreenCover(` and `.inspector(` with an `isPresented:` or `item:` argument (an enum case
#   such as `.sheet(title, .repair)` is not one), whose state must belong to a model the scope reaches;
# - a question or message of the window's prompts: `prompts.confirm(`, `prompts.inform(`, `prompts.chooseReaction(`,
#   `prompts.askForPerson(`, `prompts.chooseConversation(`, and a sheet begun through the window's sheets:
#   `sheets.begin(` (WindowSheets);
# - a sheet through the helpers that name it (SheetWindow.swift; DESIGN.md's accessibility section): a sheet window's
#   `.begin(on:`, an alert's `SheetWindow.begin(`, and a form sheet's `presentSheet(`.
#
# A new presenter therefore cannot show account content past the scope: it either calls the scope or names the reason
# it may not need to. Matched on the code view (comments gone, string contents blanked). Each finding's symbol is the
# function, initialiser or computed property it stands in, so an allowlist entry `path:function  # tag: reason` lifts
# the calls of one function. Every entry's reason starts with a tag (Lint::Tags):
#
# - `scope:` the scope itself, or the window's prompts that only the scope reaches;
# - `owned:` a presenter inside a container the scope registers and closes (the media viewers, the call window and ring
#   mirror, a form or details window, whose sheets and popovers end with it, Settings' account panes, whose sheets are
#   their account's models' state, the quit alert, registered with every account it names);
# - `app:` a presentation that shows nothing of an account (the main window, Help, Export Logs, Settings' window, the
#   sign-in, onboarding, a message that an account is not signed in);
# - `files:` a panel of the Mac's own files, which names nothing of an account;
# - `unshown:` a view the app never shows (only tests and renders host it).
package Lint::Rule::L40;

use strict;
use warnings;
use Lint::SwiftText;
use Lint::Tags;

# The tags of allowlist reasons (Lint::Tags); none takes a value.
my %TAGS = map { $_ => 1 } qw(scope owned app files unshown);

# The folders scanned.
my $SCANNED = qr{^Sources/(?:FabricAppRole|FabricUI)/};

# The message tail every finding shares.
my $WHY = 'show what belongs to an account through its AccountUIScope, which closes it when the account leaves, or list the '
    . 'function in scripts/allow/L40.txt with why it needs no scope (DESIGN.md 3.19)';

# The calls: pattern (its first group locates the finding and names it), and what the call does.
my @CHECKS = (
    [qr/\.\s*(orderFront|orderFrontRegardless|makeKeyAndOrderFront|orderWindow)\s*\(/a, 'puts a window on screen'],
    [qr/(?<![A-Za-z0-9_])(showWindow)\s*\(/a, 'puts a window on screen'],
    [qr/(?<![A-Za-z0-9_])(beginSheet|beginSheetModal|beginCriticalSheet|runModal)\s*\(/a, 'runs a sheet or a modal session'],
    [qr/(?<![A-Za-z0-9_])(presentAsSheet|presentAsModalWindow)\s*\(/a, 'presents a sheet or a modal window'],
    [qr/(?<![A-Za-z0-9_])(asPopoverRelativeTo)\s*:/a, 'presents a popover'],
    [qr/\.\s*show\s*\(\s*(relativeTo)\s*:/a, 'shows a popover'],
    [qr/(?<![A-Za-z0-9_])prompts\s*\??\s*\.\s*(confirm|inform|chooseReaction|askForPerson|chooseConversation)\s*\(/a, 'asks a question or shows a message'],
    [qr/(?<![A-Za-z0-9_])sheets\s*\??\s*\.\s*(begin)\s*\(/a, 'begins a sheet through the window\'s sheets'],
    [qr/\.\s*(begin)\s*\(\s*on\s*:/a, 'begins a sheet window'],
    [qr/(?<![A-Za-z0-9_])SheetWindow\s*\.\s*(begin)\s*\(/a, 'begins an alert as a sheet'],
    [qr/(?<![A-Za-z0-9_])(presentSheet)\s*\(/a, 'presents a sheet'],
    [qr/\.\s*(sheet|alert|popover|confirmationDialog|fileImporter|fileExporter|fullScreenCover|inspector)\s*\((?:[^()]|\([^()]*\))*?(?<![A-Za-z0-9_])(?:isPresented|item)\s*:/a,
        'presents a SwiftUI sheet, alert, popover or dialog'],
);

return {
    id => 'L40',
    bases => ['Sources/FabricAppRole', 'Sources/FabricUI'],
    lists => { allow => 1, debt => 0, folders => 0 },
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ $SCANNED },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $text = Lint::SwiftText::text($file);
        my $string = $text->{text};
        my @findings;
        for my $check (@CHECKS) {
            my ($pattern, $does) = @$check;
            while ($string =~ /$pattern/g) {
                my ($at, $name) = ($-[1], $1);
                next if substr($string, 0, $at) =~ /(?<![A-Za-z0-9_])func\s+$/;
                my $function = Lint::SwiftText::function_before($string, $at);
                my $line = Lint::SwiftText::line_of($text, $at);
                push @findings, {
                    at => $at, path => $rel, symbol => $function,
                    text => Lint::finding('L40', $rel, $line, "$name in $function $does outside an account's scope; $WHY"),
                };
            }
        }
        @findings = sort { $a->{at} <=> $b->{at} } @findings;
        delete $_->{at} for @findings;
        return (\@findings);
    },
    finish => sub {
        my ($context) = @_;
        my $changed = $context->{changed};
        return [] if $changed && !$changed->{'scripts/allow/L40.txt'};
        return [Lint::Tags::check($context, 'L40', \%TAGS)];
    },
};
