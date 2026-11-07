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
# - a process kill: the system call `kill(pid, signal)` (free, `Darwin.` or `Glibc.`, two unlabelled arguments) with
#   `SIGKILL` (or 9), every other call of a kill verb, whatever its arguments (`kill()`: `ProcessController.kill`,
#   `SystemHost.kill`, a rig host's kill; `kill(pid)`, `host.kill(signal: .kill)`: a test's own verb), a ManagedProcess
#   kill (`send(.kill)`, `ProcessSignal.kill`), and `terminate()` on a Foundation `Process` the file declares
#   (`let child = Process()`, `child: Process`) used as a kill: anywhere but inside a `defer` block, where it is
#   teardown.
#
# The body of a kill verb without parameters (`func kill()`) is the verb itself, not a kill: its callers are the
# findings. A kill verb with parameters gets no such exemption: its body is judged like any code, and its callers are
# findings too, so a helper such as `func kill(_ child: pid_t)` cannot carry a real kill past the per-store count. A
# kill verb called with only a trailing closure (`world.kill { instant in ... }`, the SQLite test world's in-process
# kill) is no call this rule matches; a verb of that shape that kills a process is found in its body. Matched on the
# code view (comments gone, string contents blanked); rule text and the control command are matched in string literals.
# Each finding's symbol is the function, initialiser or computed property it stands in, so an allowlist entry
# `path:function  # tag: reason` lifts the kills of one test.
#
# Every allowlist entry's reason starts with a tag (docs/TESTING.md rule 5):
#
# - `store:<kind>:` the one real SIGKILL test of a store kind, a case of `StoreFileKind`
#   (Sources/FabricStore/Files/StoreFileKind.swift, read by this rule). A store kind has at most one such entry, so
#   the rule counts them: a second entry for one kind is a finding, as is a kind the enum does not have. A `--changed`
#   run judges the entries when either the allowlist or StoreFileKind.swift changed, so a renamed or removed case is
#   caught by the change that makes it (scripts/test-runtime-edges.txt selects lint for that file).
# - `harness:` the harness's own process verbs and their self-tests (the lifeline, the process controller, a peer's
#   teardown escalation).
# - `tooling:` the runner's and the scratch facility's stand-in tests.
# - `opt-in:` a check of an opt-in suite (platform, gui), which drives the real system and never runs in a gating run.
# - `real-process:` a test whose subject is a real process ending (a measured parent's exit), not a store's crash.
#
# L25's migration debt is paid: scripts/debt/L25.txt holds only its header, and as debt only shrinks
# (`scripts/lint.sh --gate`) no entry can come back, so every kill or process-wide arming in test code is either
# allowlisted with its tag or a finding.
package Lint::Rule::L25;

use strict;
use warnings;
use Lint::SwiftText;
use Lint::Tags;

# The packages that may own L25 debt: the unfinished ports that once had suites killing processes or arming crash
# points process-wide. None owns an entry now; the list stays so a debt line's owner is still judged. A package that
# lands leaves this list, so `--debt-owner` never names a finished one.
our @OWNERS = qw(I-SYNC-ENGINE P-LATENCY-UI S-REAL-PROCESS);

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

# arguments($text): the top-level arguments of a call's argument text, split at the commas outside any bracket; none
# for an empty call.
sub arguments {
    my ($text) = @_;
    return () if $text =~ /\A\s*\z/;
    my (@arguments, $depth);
    my $current = '';
    $depth = 0;
    for my $character (split //, $text) {
        $depth++ if $character =~ /[(\[{]/;
        $depth-- if $character =~ /[)\]}]/;
        if ($character eq ',' && $depth == 0) {
            push @arguments, $current;
            $current = '';
        } else {
            $current .= $character;
        }
    }
    return (@arguments, $current);
}

# system_call($before, @arguments): whether a call of `kill` is the system call `kill(pid, signal)`: free or qualified
# by `Darwin.` or `Glibc.`, with two unlabelled arguments. Any other call is a kill verb.
sub system_call {
    my ($before, @arguments) = @_;
    return 0 if $before =~ /\.\s*\z/ && $before !~ /(?<![A-Za-z0-9_.])(?:Darwin|Glibc)\s*\.\s*\z/a;
    return 0 unless @arguments == 2;
    return !grep { /\A\s*$IDENT\s*:(?!:)/ } @arguments;
}

# in_kill_verb($string, $offset): whether an offset lies in the body of a kill verb without parameters (`func kill()`),
# the verb itself; the body of a `func kill` with parameters is judged like any code.
sub in_kill_verb {
    my ($string, $offset) = @_;
    return 0 unless Lint::SwiftText::function_before($string, $offset) eq 'kill';
    my $head = substr($string, 0, $offset);
    my $parameterless = 0;
    while ($head =~ /(?<![A-Za-z0-9_.])func\s+kill(?![A-Za-z0-9_])/ga) {
        $parameterless = substr($head, pos($head)) =~ /\A\s*(?:<[^>{]*>\s*)?\(\s*\)/ ? 1 : 0;
    }
    return $parameterless;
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
            return if in_kill_verb($string, $at);
            my $function = Lint::SwiftText::function_before($string, $at);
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
        # Every parenthesised call of a function named `kill`: the system call with SIGKILL, or any kill verb.
        while ($string =~ /(?<![A-Za-z0-9_])(kill)\s*(\()/ga) {
            my ($at, $open) = ($-[1], $-[2]);
            my $before = substr($string, 0, $at);
            next if $before =~ /func\s+\z/;
            my $close = Lint::SwiftText::matching($string, $open);
            my @arguments = arguments(substr($string, $open + 1, $close - $open - 1));
            if (!@arguments) {
                $add->($at, 'kill()', $KILL_MESSAGE);
            } elsif (system_call($before, @arguments)) {
                next unless grep { /(?<![A-Za-z0-9_])SIGKILL(?![A-Za-z0-9_])/a } @arguments or $arguments[1] =~ /\A\s*9\s*\z/;
                $add->($at, 'kill(SIGKILL)', $KILL_MESSAGE);
            } else {
                $add->($at, 'kill(...)', $KILL_MESSAGE);
            }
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
        # The entries' store kinds depend on StoreFileKind as much as on the list, so a change to either judges them.
        return [] if $changed && !$changed->{'scripts/allow/L25.txt'} && !$changed->{$STORE_KINDS};
        return [allowlist_findings($context)];
    },
};
