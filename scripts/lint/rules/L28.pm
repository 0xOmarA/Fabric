# L28 Real time in the Python peers (docs/TESTING.md sections 2 and 3, BB 1.7): the peers and the proxy under
# Tests/Peers answer the tests' commands on events and wait on the proxy's clock, never on the real one. No file of
# Tests/Peers/**/*.py sleeps (`asyncio.sleep`, `time.sleep`), reads the real clock (`time.time`, `time.monotonic`,
# `time.perf_counter`, an event loop's `loop.time()` / `asyncio.get_running_loop().time()`), imports those
# functions by name, bounds a wait by a real timeout (`asyncio.wait_for`, `asyncio.timeout`) or schedules a callback
# on the loop's clock (`call_later`, `call_at`). Tests/Peers/proxy/clock.py is the proxy's clock and the one place
# its RealClock reads the real one; other exceptions are listed in scripts/allow/L28.txt (media pacing of the real
# WebRTC engine, seed scripts that run only at template build). The migration debt scripts/debt/L28.txt names the
# package that converts each entry and only shrinks (`lint.sh --gate`).
#
# Patterns match code only: comments and the contents of string literals (docstrings included) are blanked first.
package Lint::Rule::L28;

use strict;
use warnings;

# The proxy's clock, the one file that may read and sleep on the real clock.
our $PROXY_CLOCK = 'Tests/Peers/proxy/clock.py';

# The checks, in the order their findings print for a line: [class, regex, what the class is]. A finding's symbol is
# `<class>#<n>`, the n-th line of that class in the file (the scheme of L23), so a debt entry names one site.
my @CHECKS = (
    ['asyncio-sleep', qr/\basyncio\s*\.\s*sleep\s*\(/a, 'asyncio.sleep'],
    ['time-sleep', qr/\btime\s*\.\s*sleep\s*\(/a, 'time.sleep'],
    ['time-time', qr/\btime\s*\.\s*time(?:_ns)?\s*\(/a, 'time.time'],
    ['time-monotonic', qr/\btime\s*\.\s*monotonic(?:_ns)?\s*\(/a, 'time.monotonic'],
    ['perf-counter', qr/\btime\s*\.\s*perf_counter(?:_ns)?\s*\(/a, 'time.perf_counter'],
    # The event loop's clock: `loop.time()`, `self._loop.time()`, `asyncio.get_running_loop().time()`.
    ['loop-time', qr/(?:\b[A-Za-z0-9_]*loop\s*|\bget_(?:running|event)_loop\s*\(\s*\)\s*)\.\s*time\s*\(/a, 'loop.time()'],
    # The real-time functions imported by name (`from time import monotonic`, `from asyncio import sleep`).
    ['import', qr/^\s*from\s+(?:time\s+import\s+.*\b(?:time|time_ns|monotonic|monotonic_ns|perf_counter|perf_counter_ns|sleep)\b|asyncio\s+import\s+.*\b(?:sleep|wait_for|timeout|timeout_at)\b)/a,
        'a real-time function imported by name'],
    ['wait-for', qr/\basyncio\s*\.\s*(?:wait_for|timeout|timeout_at)\s*\(/a, 'asyncio.wait_for or asyncio.timeout'],
    ['call-later', qr/\.\s*call_(?:later|at)\s*\(/a, 'call_later or call_at'],
);

# The message of a finding of one class.
sub message {
    my ($what) = @_;
    return "real time in a Python peer ($what); answer on events or wait on the proxy's clock (Tests/Peers/proxy/clock.py) (docs/TESTING.md 2)";
}

# code_lines(\@lines): the lines of a Python file with every comment removed and the contents of every string literal
# blanked (`"..."` becomes `""`, a triple-quoted string spanning lines keeps its quotes and loses its contents), so a
# docstring or comment that names `asyncio.sleep` never counts. String prefixes (r, b, f, u) need no handling: the
# characters before the quote are code, and a backslash keeps the next character inside every kind of literal.
sub code_lines {
    my ($lines) = @_;
    my @out;
    my $quote = '';
    for my $line (@$lines) {
        my $out = '';
        my $i = 0;
        my $n = length $line;
        while ($i < $n) {
            my $c = substr($line, $i, 1);
            if ($quote ne '') {
                if ($c eq '\\') { $i += 2; next }
                if (substr($line, $i, length $quote) eq $quote) {
                    $out .= $quote;
                    $i += length $quote;
                    $quote = '';
                    next;
                }
                $i++;
                next;
            }
            last if $c eq '#';
            if ($c eq '"' || $c eq "'") {
                my $q = substr($line, $i, 3) eq $c x 3 ? $c x 3 : $c;
                $out .= $q;
                $i += length $q;
                $quote = $q;
                next;
            }
            $out .= $c;
            $i++;
        }
        # A single-quoted string ends with its line (an unterminated one is a syntax error); a triple-quoted one goes on.
        $quote = '' if length($quote) == 1;
        push @out, $out;
    }
    return \@out;
}

# The run-17 packages that own this rule's migration debt: each debt reason starts with one of them and a colon
# (`path:<class>#<n>  # <OWNER>: what`), so `scripts/lint.sh --debt-owner <OWNER>` lists what a package still has to
# convert.
our @OWNERS = qw(
    F-PEER-HOST F-PROXY-MUX F-PROXY-TIMERS I-E2EE I-SYNC-ENGINE I-VERIFICATION U-UI-GALLERY
);

return {
    id => 'L28',
    lists => { allow => 1, debt => 1, folders => 0, owners => \@OWNERS },
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'py' && $rel =~ m{^Tests/Peers/} && $rel ne $PROXY_CLOCK },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $lines = code_lines($file->lines);
        my (@findings, %ordinal);
        for my $index (0 .. $#$lines) {
            for my $check (@CHECKS) {
                my ($class, $regex, $what) = @$check;
                next unless $lines->[$index] =~ $regex;
                my $symbol = $class . '#' . ++$ordinal{$class};
                push @findings, {
                    text => Lint::finding('L28', $rel, $index + 1, message($what) . " [$symbol]"), path => $rel, symbol => $symbol,
                };
            }
        }
        return (\@findings);
    },
};
