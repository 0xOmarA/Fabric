# L25 Crash arming and process kills (BB 1.7; docs/TESTING.md rule 5, section 2 "Crash injection", section 3): crash
# safety is checked by in-process fault injection (a CrashScope's `fail`, `halt` and `pause`, CrashMatrix, the test
# VFS), so test code (Tests/ and the test-support targets of Lint::SwiftText) neither arms crash points process-wide
# nor kills a process outside scripts/allow/L25.txt:
#
# - process-wide arming: `CrashPoints.arm` (a call or a reference), which every test of the process sees, the test
#   host's `"crashAt"` control command, which arms the host's process-wide points (a rule without `=fail` kills it),
#   and `CrashPoints.parse(`, which turns rule text into the process-wide rules a spawned host is armed with (again, a
#   rule without `=fail` kills it);
# - a terminating crash-point rule: `action: .terminate`, `CrashPointAction.terminate`, `CrashPointRule.terminating(`
#   and rule text with `=terminate` in a string literal, each of which ends a process with SIGKILL at the point;
# - a process kill: `kill(` with `SIGKILL` (or 9), a kill verb called with no arguments (`kill()`:
#   `ProcessController.kill`, `SystemHost.kill`, a rig host's kill), a ManagedProcess kill (`send(.kill)`,
#   `ProcessSignal.kill`), and `terminate()` on a Foundation `Process` the file declares (`let child = Process()`,
#   `child: Process`) used as a kill: anywhere but inside a `defer` block, where it is teardown.
#
# The body of a function named `kill` is the verb itself, not a kill: its callers are the findings. Matched on the code
# view (comments gone, string contents blanked); rule text and the control command are matched in string literals.
# Each finding's symbol is the function, initialiser or computed property it stands in, so an allowlist entry
# `path:function  # tag: reason` lifts the kills of one test.
#
# Every allowlist entry's reason starts with a tag (docs/TESTING.md rule 5):
#
# - `store:<kind>:` the one real SIGKILL test of a store kind, a case of `StoreFileKind`
#   (Sources/FabricStore/Files/StoreFileKind.swift, read by this rule). A store kind has at most one such entry, so
#   the rule counts them: a second entry for one kind is a finding, as is a kind the enum does not have.
# - `harness:` the harness's own process verbs and their self-tests (the lifeline, the process controller, a peer's
#   teardown escalation).
# - `tooling:` the runner's and the scratch facility's stand-in tests.
# - `opt-in:` a check of an opt-in suite (platform, gui), which drives the real system and never runs in a gating run.
# - `real-process:` a test whose subject is a real process ending (a measured parent's exit), not a store's crash.
#
# Migration debt in scripts/debt/L25.txt names its owning package first; the packages that port or delete those
# tests zero it.
package Lint::Rule::L25;

use strict;
use warnings;
use Lint::SwiftText;
use Lint::Tags;

# The packages that may own L25 debt: the ports and deletions of the system suites that still kill processes.
our @OWNERS = qw(CR-LIFECYCLE I-SEND-DOCS P-LATENCY-UI S-PORT-PN S-PORT-REST S-REAL-PROCESS);

# The file that declares the store kinds whose real kills the allowlist counts.
our $STORE_KINDS = 'Sources/FabricStore/Files/StoreFileKind.swift';

# The tags of allowlist reasons (Lint::Tags): `store:<kind>:` takes a value, the others none.
my %TAGS = (store => 2, harness => 1, tooling => 1, 'opt-in' => 1, 'real-process' => 1);

my $IDENT = qr/[A-Za-z_][A-Za-z0-9_]*/a;

# Code-view checks: pattern (its first group locates the finding), the name a finding gives it, its message.
my @CODE_CHECKS = (
    [qr/(?<![A-Za-z0-9_])(CrashPoints)\s*\.\s*arm(?![A-Za-z0-9_])/a, 'CrashPoints.arm',
        'arms a crash point for the whole test process, so every parallel test reaches it; arm a task-local scope with CrashPoints.withRules (docs/TESTING.md 2 "Crash injection")'],
    [qr/(?<![A-Za-z0-9_])(CrashPoints)\s*\.\s*parse\s*\(/a, 'CrashPoints.parse',
        'parses crash-point rule text into the process-wide rules a spawned host is armed with, and a rule without =fail kills it with SIGKILL; arm CrashScopeRule values in a task-local scope with CrashPoints.withRules (docs/TESTING.md 2 "Crash injection")'],
    [qr/(?<![A-Za-z0-9_])action\s*:\s*(?:CrashPointAction\s*)?\.\s*(terminate)(?![A-Za-z0-9_])/a, 'terminate',
        'a terminating crash point kills the process with SIGKILL; halt a crash world in process instead (docs/TESTING.md rule 5)'],
    [qr/(?<![A-Za-z0-9_])CrashPointAction\s*\.\s*(terminate)(?![A-Za-z0-9_])/a, 'terminate',
        'a terminating crash point kills the process with SIGKILL; halt a crash world in process instead (docs/TESTING.md rule 5)'],
    [qr/\.\s*(terminating)\s*\(/a, 'terminate',
        'a terminating crash point kills the process with SIGKILL; halt a crash world in process instead (docs/TESTING.md rule 5)'],
    [qr/(?<![A-Za-z0-9_])send\s*\(\s*(?:ProcessSignal\s*)?\.\s*(kill)\s*\)/a, 'send(.kill)',
        'kills a process with SIGKILL; halt a crash world in process instead (docs/TESTING.md rule 5)'],
    [qr/(?<![A-Za-z0-9_])ProcessSignal\s*\.\s*(kill)(?![A-Za-z0-9_])/a, 'send(.kill)',
        'kills a process with SIGKILL; halt a crash world in process instead (docs/TESTING.md rule 5)'],
);

# The message of a kill verb and of a `kill(` with SIGKILL.
my $KILL_MESSAGE = 'kills a process with SIGKILL; halt a crash world in process instead (docs/TESTING.md rule 5)';

# String checks (the full view: comments gone, string literals kept).
my @STRING_CHECKS = (
    [qr/"[^"\n]*?=(terminate)(?![A-Za-z0-9_])/a, 'terminate',
        'crash-point rule text with =terminate kills the process with SIGKILL; halt a crash world in process instead (docs/TESTING.md rule 5)'],
    [qr/"(crashAt)"/a, 'crashAt',
        'arms a host\'s process-wide crash points over its control line, and a rule without =fail kills it with SIGKILL; halt a crash world in process instead (docs/TESTING.md rule 5)'],
);

# ranges($string, $pattern): the [open, close] offsets of every block that $pattern's match opens with its last
# character (`defer {`).
sub ranges {
    my ($string, $pattern) = @_;
    my @ranges;
    while ($string =~ /$pattern/g) {
        my $open = pos($string) - 1;
        push @ranges, [$open, Lint::SwiftText::matching($string, $open)];
        pos($string) = $open + 1;
    }
    return @ranges;
}

# inside($offset, @ranges): whether an offset lies within one of the ranges.
sub inside {
    my ($offset, @ranges) = @_;
    for my $range (@ranges) { return 1 if $offset > $range->[0] && $offset < $range->[1] }
    return 0;
}

# process_names($string): the names the file declares as a Foundation Process: a constant or variable typed or
# initialised as one, and a parameter of that type.
sub process_names {
    my ($string) = @_;
    my %names;
    my $PROCESS = qr/(?<![A-Za-z0-9_.])(?:Foundation\s*\.\s*)?Process(?![A-Za-z0-9_.])/a;
    $names{$1} = 1 while $string =~ /(?:let|var)\s+($IDENT)\s*(?::\s*$PROCESS[?!]?|=\s*$PROCESS\s*\(\s*\))/g;
    $names{$1} = 1 while $string =~ /[(,]\s*(?:$IDENT\s+)?($IDENT)\s*:\s*$PROCESS[?!]?\s*[,)=]/g;
    return \%names;
}

# store_kinds($root): the cases of StoreFileKind, or undef when the file is missing or declares none.
sub store_kinds {
    my ($root) = @_;
    my $content = Lint::slurp("$root/$STORE_KINDS");
    return undef unless defined $content;
    return undef unless $content =~ /enum\s+StoreFileKind\b[^{]*\{/g;
    my $open = pos($content) - 1;
    my $body = substr($content, $open, Lint::SwiftText::matching($content, $open) - $open);
    my @kinds;
    while ($body =~ /^[\t ]*case[\t ]+([a-z][A-Za-z0-9_]*(?:[\t ]*,[\t ]*[a-z][A-Za-z0-9_]*)*)[\t ]*$/mg) {
        push @kinds, split /[\t ]*,[\t ]*/, $1;
    }
    return @kinds ? \@kinds : undef;
}

# allowlist_findings($context): the tag findings of scripts/allow/L25.txt (Lint::Tags): a reason without a tag, a
# store kind the enum does not have, and a second entry for one store kind.
sub allowlist_findings {
    my ($context) = @_;
    my $root = $context->{root};
    my (%first, $kinds, $unreadable);
    my $visit = sub {
        my ($entry, $word, $kind, $add) = @_;
        return unless $word eq 'store' && !$unreadable;
        $kinds //= store_kinds($root);
        if (!defined $kinds) {
            $unreadable = 1;
            $context->{error}->("rule L25 cannot read the cases of StoreFileKind from $STORE_KINDS, so it cannot count the store: entries of scripts/allow/L25.txt");
            return;
        }
        if (!grep { $_ eq $kind } @$kinds) {
            $add->($entry, "allowlist entry $entry->{key} names store kind `$kind`, which is no case of StoreFileKind (" . join(', ', @$kinds) . ")");
        } elsif (defined $first{$kind}) {
            $add->($entry, "allowlist entry $entry->{key} is a second real kill of store kind $kind (the first is line $first{$kind}); a store kind has at most one real SIGKILL test (docs/TESTING.md rule 5)");
        } else {
            $first{$kind} = $entry->{line};
        }
    };
    my @findings = Lint::Tags::check($context, 'L25', \%TAGS, $visit);
    return $unreadable ? () : @findings;
}

return {
    id => 'L25',
    bases => ['Tests'],
    lists => { allow => 1, debt => 1, folders => 0, owners => \@OWNERS },
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && Lint::SwiftText::is_test_code($rel) },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $text = Lint::SwiftText::text($file);
        my $string = $text->{text};
        # The full view (string literals kept) as one text with its own line starts: its lines can be longer than the
        # code view's, so a match in it is placed at the start of the same line of the code view.
        my @full_starts;
        my $full = '';
        for my $line (@{ Lint::SwiftText::full($file) }) {
            push @full_starts, length $full;
            $full .= "$line\n";
        }
        my $code_offset = sub {
            my ($at) = @_;
            my $line = Lint::SwiftText::line_of({ starts => \@full_starts }, $at);
            return $text->{starts}[$line - 1] // 0;
        };
        my (@findings, %seen);
        # One finding per site and kind: `action: CrashPointAction.terminate` matches two patterns at one offset.
        my $add = sub {
            my ($at, $name, $message) = @_;
            return if $seen{"$at $name"}++;
            my $function = Lint::SwiftText::function_before($string, $at);
            return if $function eq 'kill';
            my $line = Lint::SwiftText::line_of($text, $at);
            push @findings, {
                at => $at, path => $rel, symbol => $function,
                text => Lint::finding('L25', $rel, $line, "$name in $function: $message"),
            };
        };
        for my $check (@CODE_CHECKS) {
            my ($pattern, $name, $message) = @$check;
            $add->($-[1], $name, $message) while $string =~ /$pattern/g;
        }
        for my $check (@STRING_CHECKS) {
            my ($pattern, $name, $message) = @$check;
            $add->($code_offset->($-[1]), $name, $message) while $full =~ /$pattern/g;
        }
        # `kill(` with SIGKILL or 9 among its arguments, a free call or Darwin's.
        while ($string =~ /(?:(?<![A-Za-z0-9_.])|(?<=Darwin\.)|(?<=Glibc\.))(kill)\s*(\()/ga) {
            my ($at, $open) = ($-[1], $-[2]);
            next if substr($string, 0, $at) =~ /func\s+\z/;
            my $close = Lint::SwiftText::matching($string, $open);
            my $arguments = substr($string, $open + 1, $close - $open - 1);
            next unless $arguments =~ /(?<![A-Za-z0-9_])SIGKILL(?![A-Za-z0-9_])|,\s*9\s*\z/a;
            $add->($at, 'kill(SIGKILL)', $KILL_MESSAGE);
        }
        # A kill verb called without arguments: ProcessController.kill, SystemHost.kill, a rig host's kill.
        while ($string =~ /(?<![A-Za-z0-9_])(kill)\s*\(\s*\)/ga) {
            my $at = $-[1];
            next if substr($string, 0, $at) =~ /func\s+\z/;
            $add->($at, 'kill()', $KILL_MESSAGE);
        }
        # terminate() on a Foundation Process, outside a defer block.
        my $names = process_names($string);
        if (%$names) {
            my @teardown = ranges($string, qr/(?<![A-Za-z0-9_])(?:defer|deinit)\s*\{/a);
            while ($string =~ /(?<![A-Za-z0-9_])($IDENT)\s*\.\s*(terminate)\s*\(\s*\)/g) {
                my ($name, $at) = ($1, $-[2]);
                next unless $names->{$name};
                next if inside($at, @teardown);
                $add->($at, 'Process.terminate', 'ends a process before its work is done, used as a kill; halt a crash world in process instead, or end it in teardown (docs/TESTING.md rule 5)');
            }
        }
        @findings = sort { $a->{at} <=> $b->{at} } @findings;
        delete $_->{at} for @findings;
        return (\@findings);
    },
    finish => sub {
        my ($context) = @_;
        my $changed = $context->{changed};
        return [] if $changed && !$changed->{'scripts/allow/L25.txt'};
        return [allowlist_findings($context)];
    },
};
