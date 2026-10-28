# L23 Untracked concurrency (BB 1.7, 3.7; docs/TESTING.md section 3): in Sources/, outside Sources/FabricCore/Time/
# (the time kernel builds the tracked primitives from the raw ones), no wait that a manual clock cannot see. A raw
# task group, `async let`, a raw continuation, a plain AsyncStream and a system callback keep their task busy (or
# hand the wake to something the activity count does not know), so `advance` and `settle` never see quiescence and
# hang. Each site is one of five kinds, matched on the code view (comments gone, string contents blanked):
#
# - task-group: `withTaskGroup`, `withThrowingTaskGroup`, `withDiscardingTaskGroup`, `withThrowingDiscardingTaskGroup`;
#   use `withTrackedTaskGroup` and its siblings.
# - async-let: `async let`; its child is a raw task, use a tracked group.
# - continuation: `withCheckedContinuation`, `withCheckedThrowingContinuation`, `withUnsafeContinuation`,
#   `withUnsafeThrowingContinuation`; use `TrackedContinuation.wait`, or `ExternalWait.wait(on:)` when the wake comes
#   from outside the tracked tasks.
# - async-stream: a line that names `AsyncStream` or `AsyncThrowingStream` (a construction, a stored stream, a
#   signature, a `for await` over one), except a reference to its `.Continuation`, the producer's side; a `for await`
#   over a plain stream parks untracked, use `TrackedStream`.
# - callback: a Dispatch or system callback, `asyncAfter`, a DispatchSource handler (`setEventHandler`,
#   `setCancelHandler`, `setRegistrationHandler`), a URLSession task or delegate callback (`dataTask(`,
#   `downloadTask(`, `uploadTask(`, `webSocketTask(`, `streamTask(`, `func urlSession(`, the async `data(for:)`,
#   `bytes(for:)`, `download(for:)`, `upload(for:)` family), a NotificationCenter observer (`addObserver(`,
#   `notifications(named:)`) and an NSWorkspace callback (`.openApplication(at:`, `.open(..., configuration:`, and
#   `recycle(` or `duplicate(` on a line naming NSWorkspace), unless it stands inside the arguments or trailing closure
#   of an `ExternalWait.wait(` call, which declares the wait external.
#
# A finding carries the symbol `<kind>#<n>`: the n-th line of that kind in its file, counted from the top, so a debt
# entry `path:<kind>#<n>` stays put when unrelated lines move. Converting a site leaves the highest number of its
# kind stale (delete that entry); adding one makes a number no entry names. The migration debt in
# scripts/debt/L23.txt names its owning package first in each reason (`# C-NET: ...`), one of OWNERS; the clock
# packages zero their part (`scripts/lint.sh --debt-owner <package>`). scripts/allow/L23.txt keeps the sites that
# wait on the real world on purpose (the test harness's processes, the bench), each with a reason.
package Lint::Rule::L23;

use strict;
use warnings;

# The packages that own L23 debt: the clock and tracking packages of run-17 (docs/PLAN.md, plan workPackages).
our @OWNERS = qw(C-NET C-SYNC C-RT-A C-RT-B C-WORK-STORE C-ACCOUNT-E2EE C-MEDIA-VOIP-NOTIFY C-UI C-APP C-AGENT H-CLOCK);

# The folder that builds the tracked primitives and may use the raw ones.
our $TIME_FOLDER = 'Sources/FabricCore/Time/';

# A balanced generic argument list, up to three levels deep (`<Result<Data, Error>>`).
my $GENERIC = '<(?:[^<>]|<(?:[^<>]|<[^<>]*>)*>)*>';

# The kinds in the order their findings print for one line, each with its pattern and message.
my @KINDS = (
    ['task-group', qr/\bwith(?:Throwing)?(?:Discarding)?TaskGroup\b/a,
        'raw task group outside FabricCore/Time; use withTrackedTaskGroup or a sibling (BB 3.7)'],
    ['async-let', qr/\basync\s+let\b/a,
        'async let outside FabricCore/Time starts an untracked child; use withTrackedTaskGroup (BB 3.7)'],
    ['continuation', qr/\bwith(?:Checked|Unsafe)(?:Throwing)?Continuation\b/a,
        'raw continuation outside FabricCore/Time; use TrackedContinuation.wait or ExternalWait.wait(on:) (BB 3.7)'],
    ['async-stream', qr/\bAsync(?:Throwing)?Stream\b(?!\s*(?:$GENERIC)?\s*\.\s*Continuation\b)/a,
        'plain AsyncStream outside FabricCore/Time; waiting on it is untracked, use TrackedStream (BB 3.7)'],
);

# The callbacks that only an enclosing ExternalWait.wait( makes acceptable.
my $CALLBACK = qr/
    \basyncAfter\s*\(
  | \.\s*set(?:Event|Cancel|Registration)Handler\b
  | \b(?:dataTask|downloadTask|uploadTask|webSocketTask|streamTask)\s*\(
  | \bfunc\s+urlSession\s*\(
  | \.\s*(?:data|bytes|download|upload)\s*\(\s*(?:for|from)\s*:
  | \baddObserver\s*\(
  | \.\s*notifications\s*\(\s*named\s*:
  | \.\s*openApplication\s*\(\s*at\s*:
  | \.\s*open\s*\([^()]*,\s*configuration\s*:
  | \bNSWorkspace\b.*\.\s*(?:recycle|duplicate)\s*\(
/ax;
my $CALLBACK_MESSAGE = 'system callback outside ExternalWait; declare the wait with ExternalWait.wait(on:) (BB 3.7)';

# The opening parenthesis of an ExternalWait.wait call.
my $EXTERNAL = qr/\bExternalWait\s*\.\s*wait\s*\(/a;

# callback_lines(\@code): the 1-based numbers of the lines with a callback outside every ExternalWait.wait call. A
# call's region is its argument list plus a trailing closure that follows it (across lines), tracked by the nesting
# of parentheses and braces on the code view, where string contents are blank.
sub callback_lines {
    my ($code) = @_;
    my (@numbers, @regions);
    my $depth = 0;
    my $trailing;
    for my $index (0 .. $#$code) {
        my $line = $code->[$index];
        my (%opens, %hits);
        while ($line =~ /$EXTERNAL/g) { $opens{ pos($line) - 1 } = 1 }
        while ($line =~ /$CALLBACK/g) { $hits{ $-[0] } = 1 }
        my $outside = 0;
        for my $at (0 .. length($line) - 1) {
            my $char = substr($line, $at, 1);
            if (defined $trailing && $char =~ /\S/) {
                push @regions, $depth if $char eq '{' && $depth == $trailing;
                undef $trailing;
            }
            push @regions, $depth if $opens{$at};
            $outside = 1 if $hits{$at} && !@regions;
            if ($char eq '(' || $char eq '{') {
                $depth++;
            } elsif ($char eq ')' || $char eq '}') {
                $depth--;
                if (@regions && $depth == $regions[-1]) {
                    pop @regions;
                    $trailing = $depth if $char eq ')';
                }
            }
        }
        push @numbers, $index + 1 if $outside;
    }
    return @numbers;
}

return {
    id => 'L23',
    bases => ['Sources'],
    lists => { allow => 1, debt => 1, folders => 0, owners => \@OWNERS },
    wants => sub {
        my ($rel, $kind) = @_;
        return $kind eq 'swift' && $rel =~ m{^Sources/} && substr($rel, 0, length $TIME_FOLDER) ne $TIME_FOLDER;
    },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $code = $file->l16->{code};
        my %lines;
        for my $kind (@KINDS) {
            my ($name, $pattern, $message) = @$kind;
            $lines{$name} = [map { [$_, $message] } Lint::hits($code, $pattern)];
        }
        $lines{callback} = [map { [$_, $CALLBACK_MESSAGE] } callback_lines($code)];
        my @findings;
        for my $name ((map { $_->[0] } @KINDS), 'callback') {
            my $ordinal = 0;
            for my $hit (@{ $lines{$name} }) {
                my ($number, $message) = @$hit;
                my $symbol = $name . '#' . ++$ordinal;
                push @findings, {
                    key => $file->key * 1_000_000 + $number,
                    text => Lint::finding('L23', $rel, $number, "$message [$symbol]"), path => $rel, symbol => $symbol,
                };
            }
        }
        return (\@findings);
    },
};
