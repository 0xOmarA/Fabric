# L19 Deadline polling (docs/TESTING.md sections 2 and 3, BB 1.7): test code waits on events, never by polling a
# condition until a deadline. In Swift files under Tests/ and in the test-code targets of Sources (FabricTest*,
# FabricBench, FabricHost, FabricHostKit, FabricTestDriver, FabricPlatformProbe), no call or declaration of `eventually`,
# `eventuallyFinds` or `withinDeadline`; no function that takes both a timeout and an interval (a polling helper under
# another name); and no `Task.yield()` inside a loop (yielding until something happens is polling without a clock).
# Each finding carries its file and the symbol `<class>#<n>`, the n-th line of that class in the file (the scheme of
# L23 and Lint::RealTime), so scripts/allow/L19.txt and the migration debt scripts/debt/L19.txt lift one site, and
# `lint.sh --gate` refuses a debt entry develop does not have. Patterns match the code view of Lint::Views::split_lines
# (comments removed, the contents of every string literal blanked, interpolations kept as code).
package Lint::Rule::L19;

use strict;
use warnings;

# The polling helpers of FabricTestHarness and their copies, called or declared (a trailing closure or generic
# clause counts as a call).
my $HELPER = qr/(?<![A-Za-z0-9_])(eventually|eventuallyFinds|withinDeadline)\s*[({<]/a;
# A function declaration, whose parameter list is read up to its closing parenthesis, over several lines if needed.
my $FUNC = qr/(?<![A-Za-z0-9_])func\s+[A-Za-z_][A-Za-z0-9_]*/a;
# A parameter (label or name) that bounds a wait by a timeout, and one that sets a polling interval: the word inside
# an identifier (`timeout`, `maxTimeout`, `timeoutSeconds`), the rest of that identifier, then the colon of its type,
# with the parameter's name between when the identifier is its label (`within timeout:`, `timeout limit:`).
my $TIMEOUT = qr/[Tt]imeout[A-Za-z0-9_]*\s*(?:[A-Za-z_][A-Za-z0-9_]*\s*)?:/a;
my $INTERVAL = qr/[Ii]nterval[A-Za-z0-9_]*\s*(?:[A-Za-z_][A-Za-z0-9_]*\s*)?:/a;
# The tokens of the loop scan: braces, parentheses and square brackets, loop keywords and the yield. A `for` or
# `while` that is an argument label (`label(for name: String)`, `prefix(while: { ... })`) is told from a loop by its
# place, not its spelling: a label sits inside parentheses, a loop statement at bracket depth 0 of its brace frame.
my $TOKEN = qr/(\{|\}|[()\[\]]|(?<![A-Za-z0-9_.])for\s+|(?<![A-Za-z0-9_.])while(?![A-Za-z0-9_])|(?<![A-Za-z0-9_.])repeat\s*(?=\{)|\bTask\s*\.\s*yield\s*\()/a;

# The class of each polling helper.
my %HELPER_CLASS = (eventually => 'eventually', eventuallyFinds => 'eventually-finds', withinDeadline => 'within-deadline');
# The messages of the classes.
my %MESSAGE = (
    helper => 'polling helper (%s); wait on an event (CommitWait, awaitRequest, settle) instead of polling until a deadline (docs/TESTING.md 2)',
    'timeout-interval' => 'polling helper (a function taking a timeout and an interval); wait on an event instead of polling until a deadline (docs/TESTING.md 2)',
    'yield-loop' => 'Task.yield() in a loop; wait on an event or settle the ManualTimeSource instead of yielding until something happens (docs/TESTING.md 2)',
);

# parameter_list(\@lines, $index, $start): the text of a function's parameter list from the `func` at column `start`
# of line `index` up to its closing parenthesis, its lines joined by a space; empty (no parameter to match) when none
# closes before the end of the file, as when a regex literal in a default value holds an unbalanced `(`.
sub parameter_list {
    my ($lines, $index, $start) = @_;
    my ($depth, $text, $opened) = (0, '', 0);
    for my $line_index ($index .. $#$lines) {
        my $line = $lines->[$line_index];
        my $from = $line_index == $index ? $start : 0;
        for my $position ($from .. length($line) - 1) {
            my $character = substr($line, $position, 1);
            if ($character eq '(') { $depth++; $opened = 1 }
            elsif ($character eq ')') { $depth-- }
            elsif (!$opened && $character eq '{') { return '' }
            $text .= $character if $opened;
            return $text if $opened && $depth == 0;
        }
        $text .= ' ';
    }
    return '';
}

# The run-17 packages that own this rule's migration debt: each debt reason starts with one of them and a colon
# (`path:<class>#<n>  # <OWNER>: what`), so `scripts/lint.sh --debt-owner <OWNER>` lists what a package still has to
# convert.
our @OWNERS = qw(
    C-ACCOUNT-E2EE C-AGENT C-APP C-MEDIA-VOIP-NOTIFY C-NET CR-CRYPTO CR-LIFECYCLE CR-NOTIFY CR-PARITY
    CR-POWER CR-STORAGE F-PEER-HOST F-PROC-IO F-PROXY-MUX H-PROCESS-RIG H-RIG-CORE I-E2EE I-FIXTURES
    I-GUEST I-HARNESS I-PAGINATION-REPAIR I-QUIRKS I-SEND-DOCS I-SYNC-ENGINE P-LATENCY-UI S-CALLS
    S-CATCHUP S-HANDOVER S-IDLE-RESIDUE S-PORT-PN S-PORT-REST S-REAL-PROCESS U-ACCOUNT U-APP-SCENE
    U-APP-WINDOW U-MISC U-PRES U-UI-GALLERY U-UI-SURFACE U-UI-WAITS U-WORK
);

return {
    id => 'L19',
    bases => ['Tests'],
    lists => { allow => 1, debt => 1, folders => 0, owners => \@OWNERS },
    wants => sub {
        my ($rel, $kind) = @_;
        return $kind eq 'swift'
            && $rel =~ m{^(?:Tests/|Sources/(?:FabricTest[A-Za-z]*|FabricBench|FabricHost|FabricHostKit|FabricTestDriver|FabricPlatformProbe)/)};
    },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $lines = $file->l16->{code};
        my (@findings, %ordinal);
        my $add = sub {
            my ($number, $class, $message) = @_;
            my $symbol = $class . '#' . ++$ordinal{$class};
            push @findings, { text => Lint::finding('L19', $rel, $number, "$message [$symbol]"), path => $rel, symbol => $symbol };
        };
        # One frame per open brace, under a frame for the file: its kind (`loop` for a loop body, `other` for any
        # other block or closure), how many parentheses and square brackets are open inside it, and whether a loop
        # keyword in it waits for its body. Only a keyword at bracket depth 0 of its frame is a loop statement; one
        # inside parentheses or brackets is an argument label. A loop's body is the first `{` after its keyword at
        # depth 0: a `{` inside the header's parentheses or brackets, such as the closure of
        # `while let next = queue.first(where: { $0.ready }) {`, opens an ordinary frame of its own and leaves the
        # keyword waiting.
        my @frames = ({ kind => 'other', depth => 0, pending => 0 });
        for my $index (0 .. $#$lines) {
            my $line = $lines->[$index];
            my %helpers;
            while ($line =~ /$HELPER/g) { $helpers{$1}++ }
            $add->($index + 1, $HELPER_CLASS{$_}, sprintf($MESSAGE{helper}, $_)) for sort keys %helpers;
            my $polling = 0;
            while ($line =~ /$FUNC/g) {
                my $list = parameter_list($lines, $index, $-[0]);
                $polling = 1 if $list =~ $TIMEOUT && $list =~ $INTERVAL;
            }
            $add->($index + 1, 'timeout-interval', $MESSAGE{'timeout-interval'}) if $polling;
            my $yielded = 0;
            while ($line =~ /$TOKEN/g) {
                my $token = $1;
                my $prefix = substr($line, 0, $-[0]);
                my $frame = $frames[-1];
                if ($token eq '{') {
                    my $opens = $frame->{pending} && $frame->{depth} == 0;
                    $frame->{pending} = 0 if $opens;
                    push @frames, { kind => $opens ? 'loop' : 'other', depth => 0, pending => 0 };
                } elsif ($token eq '}') {
                    pop @frames if @frames > 1;
                } elsif ($token eq '(' || $token eq '[') {
                    $frame->{depth}++;
                } elsif ($token eq ')' || $token eq ']') {
                    $frame->{depth}-- if $frame->{depth} > 0;
                } elsif ($token =~ /^(?:for|repeat)/) {
                    $frame->{pending} = 1 if $frame->{depth} == 0;
                } elsif ($token eq 'while') {
                    # The `while` of `repeat { ... } while condition` closes a loop already open; it opens none.
                    $frame->{pending} = 1 if $frame->{depth} == 0 && $prefix !~ /\}\s*\z/;
                } elsif (!$yielded && grep { $_->{kind} eq 'loop' } @frames) {
                    $add->($index + 1, 'yield-loop', $MESSAGE{'yield-loop'});
                    $yielded = 1;
                }
            }
        }
        return (\@findings);
    },
};
