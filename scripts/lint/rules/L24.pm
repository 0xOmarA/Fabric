# L24 Spawns and servers (BB 1.7; docs/TESTING.md section 2 "Servers" and "Processes", section 3): test code (Tests/
# and the test-support targets of Lint::SwiftText) runs in process first, so it starts no process and no server of
# its own outside scripts/allow/L24.txt:
#
# - no `Process()` (a Foundation process, `Foundation.Process()` included) and no `Process.run(`, no `posix_spawn` or
#   `posix_spawnp` call, no `NSWorkspace.shared.openApplication(` or `open(..., withApplicationAt:` and no exit test
#   (`#expect(processExitsWith:)`, `#require(processExitsWith:)`), each of which starts a child;
# - no `TuwunelInstance.start(`: a test reaches tuwunel through `ServerFarm.shared.tenant(_:)`, and only a test that
#   stops, damages or kills its server owns one;
# - no `.realLongPoll(reason:)` listener option: a proxy listener's long polls run on its virtual clock, so no
#   tenant's request count depends on another tenant's;
# - no `FABRIC_MAX_SERVERS`, in test code or in scripts/test.sh: the server slot cap is the harness's constant, and no
#   run reserves or resizes it (CR-W13-86).
#
# Matched on the code view (comments gone, string contents blanked), so a C program a probe writes out or a doc
# comment that names an API is none; the environment variable is matched in string literals. Each finding's symbol is
# the function, initialiser or computed property it stands in (Lint::SwiftText::function_before, `-` at file level),
# so an allowlist entry `path:function  # tag: reason` lifts the spawns of one function and a new spawn elsewhere in
# the file is a finding.
#
# Every allowlist entry's reason starts with a tag (Lint::Tags):
#
# - `harness:` the harness's own process and server machinery and its self-tests (ManagedProcess, the command
#   runners, the lifeline, instances, the seed cache, the listener's long-poll modes).
# - `tooling:` the tests of the runner, lint, the scratch facility and the scripts, which run the tools they test.
# - `oracle:` an independent counterpart that shares no code with Fabric (Python, vodozemac, the system's sqlite3, a
#   compiler).
# - `real-process:` the subject is a property of real processes: kernel locks, process exit, the launch environment,
#   code identity, a deadlock an exit test contains.
# - `own-server:` a server the test owns: it stops, damages or reconfigures it, or the farm cannot share its
#   configuration.
# - `opt-in:` a check of an opt-in suite (platform, gui, design), which never runs in a gating run.
#
# Migration debt in scripts/debt/L24.txt names its owning package first; the packages that move those fixtures onto
# tenants and rigs zero it.
package Lint::Rule::L24;

use strict;
use warnings;
use Lint::SwiftText;
use Lint::Tags;

# The packages that may own L24 debt: the fixtures that still start a server of their own.
our @OWNERS = qw(I-GUEST S-PORT-REST);

# The tags of allowlist reasons (Lint::Tags); none takes a value.
my %TAGS = map { $_ => 1 } qw(harness tooling oracle real-process own-server opt-in);

# The message of a spawn.
my $SPAWN = 'starts a child process from test code; run the subject in process (docs/TESTING.md 2 "Processes"), or allowlist the spawn in scripts/allow/L24.txt with its tag and reason';

# The message of the server cap's environment variable.
my $MAX_SERVERS = 'FABRIC_MAX_SERVERS is gone: the harness caps exclusive servers at its constant and no run reserves or resizes the cap (CR-W13-86); take a tenant of ServerFarm.shared.tenant(_:)';

# The calls, each with the name a finding gives it and its message. The captured group locates the finding.
my @CHECKS = (
    [qr/(?<![A-Za-z0-9_])((?:Foundation\s*\.\s*)?Process)\s*\(\s*\)/a, 'Process()', $SPAWN],
    [qr/(?<![A-Za-z0-9_.])((?:Foundation\s*\.\s*)?Process)\s*\.\s*run\s*\(/a, 'Process.run', $SPAWN],
    [qr/(?<![A-Za-z0-9_])(posix_spawnp?)\s*\(/a, 'posix_spawn', $SPAWN],
    [qr/(?<![A-Za-z0-9_])(openApplication)\s*\(\s*at\s*:/a, 'openApplication',
        'launches an application from test code; run the subject in process (docs/TESTING.md 2 "Processes"), or allowlist the launch in scripts/allow/L24.txt with its tag and reason'],
    [qr/(?<![A-Za-z0-9_])(open)\s*\([^()]*\bwithApplicationAt\s*:/a, 'openApplication',
        'launches an application from test code; run the subject in process (docs/TESTING.md 2 "Processes"), or allowlist the launch in scripts/allow/L24.txt with its tag and reason'],
    [qr/(?<![A-Za-z0-9_])(processExitsWith)\s*:/a, 'processExitsWith',
        'an exit test starts a child process; run the subject in process (docs/TESTING.md 2 "Processes"), or allowlist the exit test in scripts/allow/L24.txt with its tag and reason'],
    [qr/(?<![A-Za-z0-9_])(TuwunelInstance)\s*\.\s*start\s*\(/a, 'TuwunelInstance.start',
        'starts a tuwunel of its own; take a tenant of ServerFarm.shared.tenant(_:) (docs/TESTING.md 2 "Servers"), or allowlist a test that owns its server in scripts/allow/L24.txt'],
    [qr/\.\s*(realLongPoll)\s*\(\s*reason\s*:/a, '.realLongPoll',
        'turns a proxy listener\'s virtual long poll off, so its counts depend on other tenants; keep virtualLongPoll (docs/TESTING.md 2 "Servers"), or allowlist the listener in scripts/allow/L24.txt'],
);

# test_script_findings($root): a finding per line of scripts/test.sh that names FABRIC_MAX_SERVERS.
sub test_script_findings {
    my ($root) = @_;
    my $content = Lint::slurp("$root/scripts/test.sh");
    return () unless defined $content;
    my @lines = split /\n/, $content;
    return map {
        { text => Lint::finding('L24', 'scripts/test.sh', $_, $MAX_SERVERS), phase => 1, key => $_ }
    } Lint::hits(\@lines, qr/(?<![A-Za-z0-9_])FABRIC_MAX_SERVERS(?![A-Za-z0-9_])/a);
}

return {
    id => 'L24',
    bases => ['Tests'],
    lists => { allow => 1, debt => 1, folders => 0, owners => \@OWNERS },
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && Lint::SwiftText::is_test_code($rel) },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $text = Lint::SwiftText::text($file);
        my $string = $text->{text};
        my @findings;
        my $add = sub {
            my ($at, $line, $name, $message) = @_;
            my $function = Lint::SwiftText::function_before($string, $at);
            push @findings, {
                line => $line, at => $at, path => $rel, symbol => $function,
                text => Lint::finding('L24', $rel, $line, "$name in $function: $message"),
            };
        };
        for my $check (@CHECKS) {
            my ($pattern, $name, $message) = @$check;
            while ($string =~ /$pattern/g) {
                my $at = $-[1];
                $add->($at, Lint::SwiftText::line_of($text, $at), $name, $message);
            }
        }
        # The environment variable, in the full view (string literals kept), one finding per line; placed at the start
        # of the same line of the code view, whose lines can be shorter.
        my $full = Lint::SwiftText::full($file);
        for my $line (Lint::hits($full, qr/(?<![A-Za-z0-9_])FABRIC_MAX_SERVERS(?![A-Za-z0-9_])/a)) {
            $add->($text->{starts}[$line - 1] // 0, $line, 'FABRIC_MAX_SERVERS', $MAX_SERVERS);
        }
        @findings = sort { $a->{at} <=> $b->{at} } @findings;
        delete @{$_}{qw(line at)} for @findings;
        return (\@findings);
    },
    finish => sub {
        my ($context) = @_;
        my $changed = $context->{changed};
        my @findings;
        push @findings, test_script_findings($context->{root}) if !$changed || $changed->{'scripts/test.sh'};
        push @findings, Lint::Tags::check($context, 'L24', \%TAGS) if !$changed || $changed->{'scripts/allow/L24.txt'};
        return \@findings;
    },
};
