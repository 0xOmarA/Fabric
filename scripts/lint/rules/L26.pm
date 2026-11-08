# L26 Window server in tests (BB 1.7; docs/TESTING.md section 2 "UI", section 3): a gating test's result never
# depends on the window server, the attached displays or the shared pasteboard, so test code (Tests/ and the
# test-support targets of Lint::SwiftText) outside the opt-in suites makes no window-server call outside
# scripts/allow/L26.txt:
#
# - ordering a window or panel on screen: `orderFront(`, `orderFrontRegardless(`, `makeKeyAndOrderFront(`,
#   `orderWindow(`; a panel or sheet takes `SurfacePresentation.offscreen(_:)` and its recorder instead;
# - a modal session or sheet: `runModal(`, `beginSheet(`, `beginSheetModal(`, `beginCriticalSheet(`;
# - the application's window list and focus: `NSApp.windows` (and `NSApplication.shared.windows`), `orderedWindows`,
#   `keyWindow`, `mainWindow`, `NSApp.activate`, `activate(ignoringOtherApps:)`, `NSApp.run()`, `finishLaunching()`;
# - the shared pasteboard `NSPasteboard.general` (a test takes `NSPasteboard(name:)` of its own);
# - a window built with `defer: false`, which asks the window server for its device at once (`defer: true` builds it
#   only when ordered on screen, which a test never does);
# - the displays and the window server's lists: `NSScreen.main`, `NSScreen.screens`, `CGWindowListCopyWindowInfo`,
#   `CGWindowListCreateImage`, `CGMainDisplayID`.
#
# The opt-in suites drive the real system by design and are not scanned: Tests/Platform/ and Tests/XCUI/ (platform
# and gui automation) and the GUI test driver Sources/FabricTestDriver. Matched on the code view (comments gone,
# string contents blanked). Each finding's symbol is the function, initialiser or computed property it stands in, so
# an allowlist entry `path:function  # tag: reason` lifts the calls of one function.
#
# Every allowlist entry's reason starts with a tag (Lint::Tags):
#
# - `witness:` a reading of the window server whose only use is to prove that nothing reached the screen (a scene
#   that must show no window, a headless role that must own none).
# - `opt-in:` a check of an opt-in suite that lives outside the folders above (the design renders).
package Lint::Rule::L26;

use strict;
use warnings;
use Lint::SwiftText;
use Lint::Tags;

# The tags of allowlist reasons (Lint::Tags); none takes a value.
my %TAGS = map { $_ => 1 } qw(witness opt-in);

# The test code that is not scanned: the opt-in suites, which drive the real window server by design.
my @OPT_IN = ('Tests/Platform/', 'Tests/XCUI/', 'Sources/FabricTestDriver/');

# The message tail every finding shares.
my $WHY = 'a gating test never depends on the window server (docs/TESTING.md 2 "UI")';

# The calls: pattern (its first group locates the finding and fills the `%s` of the name a finding gives it), the
# name, the fix.
my @CHECKS = (
    [qr/\.\s*(orderFront|orderFrontRegardless|makeKeyAndOrderFront|orderWindow)\s*\(/a, '%s',
        'puts a window on screen; give the panel or sheet SurfacePresentation.offscreen(_:) and assert its recorder'],
    [qr/\.\s*(runModal|beginSheet|beginSheetModal|beginCriticalSheet)\s*\(/a, '%s',
        'runs a modal session or sheet on the window server; present through SurfacePresentation.offscreen(_:) and answer from its recorder'],
    [qr/(?<![A-Za-z0-9_])(?:NSApp|NSApplication\s*\.\s*shared)\s*\.\s*(windows|orderedWindows|keyWindow|mainWindow)(?![A-Za-z0-9_])/a, 'NSApp.%s',
        'reads the application\'s windows, which every test of the process shares; hold the window the test built'],
    [qr/(?<![A-Za-z0-9_])(?:NSApp|NSApplication\s*\.\s*shared)\s*\.\s*(activate|run)\s*\(/a, 'NSApp.%s',
        'activates or runs the application on the window server; drive the composition through its own entry points'],
    [qr/\.\s*(activate)\s*\(\s*ignoringOtherApps\s*:/a, '%s(ignoringOtherApps:)',
        'activates the application on the window server; drive the composition through its own entry points'],
    [qr/\.\s*(finishLaunching)\s*\(\s*\)/a, '%s',
        'finishes launching the shared application against the window server; compose the role without it'],
    [qr/(?<![A-Za-z0-9_])NSPasteboard\s*\.\s*(general)(?![A-Za-z0-9_])/a, 'NSPasteboard.%s',
        'reads or writes the pasteboard every process of the machine shares; take a pasteboard of its own with NSPasteboard(name:)'],
    [qr/(?<![A-Za-z0-9_])(defer)\s*:\s*false(?![A-Za-z0-9_])/a, '%s: false',
        'asks the window server for the window\'s device at once; build test windows with defer: true'],
    [qr/(?<![A-Za-z0-9_])NSScreen\s*\.\s*(main|screens)(?![A-Za-z0-9_])/a, 'NSScreen.%s',
        'reads the attached displays, which differ between machines; give the window an explicit frame and the render an explicit pixel size'],
    [qr/(?<![A-Za-z0-9_])(CGWindowListCopyWindowInfo|CGWindowListCreateImage|CGMainDisplayID)\s*\(/a, '%s',
        'reads the window server\'s windows or displays; assert the composition\'s own state or a SurfaceRecorder'],
);

# opt_in($rel): whether a path lies in an opt-in suite.
sub opt_in {
    my ($rel) = @_;
    for my $prefix (@OPT_IN) { return 1 if substr($rel, 0, length $prefix) eq $prefix }
    return 0;
}

return {
    id => 'L26',
    bases => ['Tests'],
    lists => { allow => 1, debt => 0, folders => 0 },
    wants => sub {
        my ($rel, $kind) = @_;
        return $kind eq 'swift' && Lint::SwiftText::is_test_code($rel) && !opt_in($rel);
    },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $text = Lint::SwiftText::text($file);
        my $string = $text->{text};
        my @findings;
        for my $check (@CHECKS) {
            my ($pattern, $label, $message) = @$check;
            while ($string =~ /$pattern/g) {
                my ($at, $name) = ($-[1], sprintf($label, $1));
                my $function = Lint::SwiftText::function_before($string, $at);
                my $line = Lint::SwiftText::line_of($text, $at);
                push @findings, {
                    at => $at, path => $rel, symbol => $function,
                    text => Lint::finding('L26', $rel, $line, "$name in $function: $message; $WHY"),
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
        return [] if $changed && !$changed->{'scripts/allow/L26.txt'};
        return [Lint::Tags::check($context, 'L26', \%TAGS)];
    },
};
