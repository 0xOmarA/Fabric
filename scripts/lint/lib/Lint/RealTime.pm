# The real-time patterns of the lint rules L17 (Swift test code) and L18 (Sources) (BB 1.7; docs/TESTING.md sections 2
# and 3). Time-dependent behaviour runs on an injected clock that the test advances, so a sleep, a reading or a
# construction of a real clock, or a timer on the real clock, in a test, or in production code outside the clock
# adapters and the composition roots that choose the system clock, is a finding.
#
# Every check is a class of real-time call. A finding carries its file and the symbol `<class>#<n>`, the n-th line of
# that class in the file counted from the top (the scheme of L23), so an allowlist or debt entry
# (`path[:symbol]  # reason`) lifts one site: a debt entry stays put when unrelated lines move, converting a site
# leaves the highest number of its class stale, and adding one makes a number no entry names, which the debt ratchet
# (`lint.sh --gate`) refuses.
package Lint::RealTime;

use strict;
use warnings;

# A real clock as the default of a typed parameter or property (`clock: any Clock<Duration> = ContinuousClock()`); a
# local `let clock = ContinuousClock()` is the plain construction check's.
my $DEFAULT_CONSTRUCTION = qr/:\s*[^=:,()]+=\s*(?:ContinuousClock|SuspendingClock)\s*\(\s*\)/a;
# A clock literal as the default of a typed parameter (`clock: some Clock<Duration> = .continuous`).
my $DEFAULT_LITERAL = qr/:\s*[^=:,()]*Clock[^=:,()]*=\s*\.(?:continuous|suspending)\b/a;

# The checks shared by L17 and L18, in the order their findings print for a line. Each is
# [class, regex, regex of lines it leaves to another check (or undef), what the class is]. They match the code view of
# Lint::Views::split_lines (comments removed, nested block comments included; the contents of every string literal
# blanked, multi-line, raw and interpolated ones included, while an interpolation's own code stays), so a word in a
# comment or a string never counts.
our @SWIFT_CHECKS = (
    # Default clocks of a parameter or property: a component that falls back to the real clock when its caller passes
    # nothing (docs/TESTING.md 2: "No defaults").
    ['default-clock', qr/(?:$DEFAULT_CONSTRUCTION|$DEFAULT_LITERAL|TimeSource\s*=\s*\.system\b)/a, undef,
        'a real clock as a default'],
    # Sleeps.
    ['task-sleep', qr/\bTask\s*\.\s*sleep\b/a, undef, 'Task.sleep'],
    ['thread-sleep', qr/\bThread\s*\.\s*sleep\b/a, undef, 'Thread.sleep'],
    # The C sleeps: `usleep(`, `nanosleep(` and Darwin's synchronous `sleep(seconds)` with an unlabelled argument; a
    # method `clock.sleep(for:)` of an injected clock, an awaited `sleep(...)` (Darwin's is not async) and a
    # declaration `func sleep(` are no real sleeps.
    ['c-sleep', qr/(?:(?<![A-Za-z0-9_.])(?:usleep|nanosleep)\s*\(|(?<![A-Za-z0-9_.])(?<!func )(?<!await )sleep\s*\(\s*(?![A-Za-z_][A-Za-z0-9_]*\s*:)(?=[^)\s]))/a,
        undef, 'usleep, nanosleep or sleep'],
    # Real clocks: their construction and their `now`.
    ['clock-construction', qr/\b(?:Continuous|Suspending)Clock\s*\(\s*\)/a, $DEFAULT_CONSTRUCTION,
        'ContinuousClock() or SuspendingClock()'],
    ['clock-now', qr/\b(?:Continuous|Suspending)Clock\s*(?:\.\s*Instant\s*)?\.\s*now\b/a, undef,
        'ContinuousClock.now or SuspendingClock.now'],
    # The process's system time source and the runtime's real instant clock.
    ['system-time', qr/(?:\bTimeSource\s*\.\s*system\b|\btime\s*:\s*\.system\b)/a, undef, 'TimeSource.system'],
    ['system-instant-clock', qr/\bSystemInstantClock\s*\(/a, undef, 'SystemInstantClock()'],
    # Readings of the system's clocks: Dispatch's (`DispatchTime.now()`, an implicit `.now()` deadline) and the C and
    # CoreFoundation clocks.
    ['dispatch-now', qr/(?:\bDispatch(?:Wall)?Time\s*\.\s*now\b|\b(?:deadline|wallDeadline)\s*:\s*\.now\s*\(|(?<![A-Za-z0-9_)\]])\.now\s*\(\s*\)\s*[+-])/a,
        undef, 'DispatchTime.now'],
    ['clock-reading', qr/\b(?:mach_absolute_time|mach_continuous_time|mach_approximate_time|clock_gettime(?:_nsec_np)?|gettimeofday|CFAbsoluteTimeGetCurrent|CACurrentMediaTime|systemUptime)\b/a,
        undef, 'a system clock reading'],
    # Scheduling on the real clock.
    ['async-after', qr/\.\s*asyncAfter\s*\(/a, undef, 'asyncAfter'],
    ['timer', qr/(?:\bTimer\s*\.\s*(?:scheduledTimer|publish)\b|(?<![A-Za-z0-9_.])Timer\s*\(|\bmakeTimerSource\b)/a, undef,
        'a Timer or timer source'],
    # Run-loop passes on the real clock: `RunLoop.current.run(...)`, `RunLoop.main.run(...)`, a run until a `Date`, and
    # CoreFoundation's `CFRunLoopRunInMode`. A `run(until:)` of a test's own source or harness is no run-loop pass.
    ['run-loop', qr/(?:\bRunLoop\s*\.\s*(?:current|main)\s*\.\s*run\s*\(|\.\s*run\s*\(\s*(?:mode\s*:[^)]*,\s*)?(?:until|before)\s*:\s*Date\b|\bCFRunLoopRunInMode\s*\()/a,
        undef, 'a run-loop pass'],
    ['wait-timeout', qr/\.\s*wait\s*\(\s*(?:wall)?[Tt]imeout\s*:/a, undef, 'a wait with a real timeout'],
);

# The check that only L17 adds: L4 already forbids `Date()` and `Date.now` in Sources outside FabricPresentation,
# FabricUI and log export, so L18 leaves the wall clock to L4.
our @TEST_ONLY_CHECKS = (
    ['date', qr/(?:(?<![A-Za-z0-9_.])Date\s*\(\s*\)|\bDate\s*\.\s*now\b|(?<![A-Za-z0-9_.])Date\s*\(\s*timeIntervalSinceNow\s*:)/a,
        undef, 'Date() or Date.now'],
);

# swift_findings($rule, $file, \@checks, $message_of): one finding per line and class that matches, in line order and,
# within a line, in the order of the checks, each with the symbol `<class>#<n>`. `message_of` turns what a class is
# into the finding's message.
sub swift_findings {
    my ($rule, $file, $checks, $message_of) = @_;
    my $rel = $file->rel;
    my $lines = $file->l16->{code};
    my (@findings, %ordinal);
    for my $index (0 .. $#$lines) {
        my $line = $lines->[$index];
        for my $check (@$checks) {
            my ($class, $regex, $unless, $what) = @$check;
            next unless $line =~ $regex;
            next if defined $unless && $line =~ $unless;
            my $symbol = $class . '#' . ++$ordinal{$class};
            push @findings, {
                text => Lint::finding($rule, $rel, $index + 1, $message_of->($what) . " [$symbol]"), path => $rel,
                symbol => $symbol,
            };
        }
    }
    return \@findings;
}

1;
