# L21 Run markers (BB 1.7; docs/TESTING.md rules 1, 6 and 7, section 3): a test passes at any load, at the
# default width and under the plain runner, so test code (Tests/ and the test-support targets of Lint::SwiftText)
# carries nothing that picks the conditions it runs under:
#
# - no fault-proxy profile sweep (`FABRIC_PROXY_PROFILE`; server quirks are `ServerFace` cases), no allocator mode
#   (`MallocSpaceEfficient`, only a footprint reading needs one), and no quiet-machine or run-alone marker
#   (`FABRIC_QUIET`, `FABRIC_ALONE`, `runAlone`, `quietMachine`, a `.quiet`, `.alone`, `.long` or `.soak` tag);
# - no `.timeLimit` trait: its clock starts before the test gets the main actor, so it counts queue time, and the
#   runner's no-progress watchdog is the only hang guard (docs/TESTING.md section 2, Waiting);
# - no condition trait (`.enabled(if:)`, `.disabled(if:)`) outside scripts/allow/L21.txt, whose entries are the
#   opt-in suites (keychain, gui, platform, report), the child-process entry points their parent test starts and the
#   generators the owner runs by hand: any other gate reads the environment to skip a test on some runs;
# - in scripts/test.sh, no `--no-parallel` outside the serial flag `COST_SERIAL=(--no-parallel)`, which `cost`,
#   admission's serial pass and `report` use (CR-W13-47).
#
# Each Swift finding's symbol is the marker it names or, for a trait, the declaration it applies to (the test
# function or suite after the attribute), so an allowlist or debt entry lifts one trait, and the debt ratchet refuses
# a new one. A test.sh finding's symbol is the `case` label or function it stands in.
package Lint::Rule::L21;

use strict;
use warnings;
use Lint::SwiftText;

# The packages that may own L21 debt (lint --debt-owner): the watchdog, which replaces the time limits, and the
# rewrites of the files that still carry markers or time limits.
my @OWNERS = qw(C-AGENT C-MEDIA-VOIP-NOTIFY CR-CRYPTO CR-LIFECYCLE CR-NOTIFY CR-POWER CR-STORAGE E-WATCHDOG I-E2EE
    I-GUEST I-HARNESS I-PAGINATION-REPAIR I-QUIRKS I-SEND-DOCS I-SYNC-ENGINE I-VERIFICATION LK-STREAMING
    P-BENCH-REPORT P-LATENCY-UI P-STORE-COUNTS S-CALLS S-CATCHUP S-HANDOVER S-IDLE-RESIDUE S-PORT-PN S-PORT-REST
    S-REAL-PROCESS U-ACCOUNT U-APP-SCENE U-APP-WINDOW U-PRES U-RT-STORE U-RT-UNIT U-SYNC-ENGINE
    U-SYNC-RECEIPTS-ADMIN U-TOOLING U-UI-GALLERY U-UI-SURFACE U-UI-WAITS U-WORK);

# Markers. The environment variables are matched where code names them, at the start of a string literal (a key
# `["FABRIC_PROXY_PROFILE"]`, an assignment `"MallocSpaceEfficient=1"`) or as an identifier; the run-alone and
# quiet-machine names as identifiers. Each alternative captures the marker that becomes the symbol.
my $VARIABLES = 'FABRIC_PROXY_PROFILE|MallocSpaceEfficient|FABRIC_(?:QUIET|ALONE|RUN_ALONE)[A-Z0-9_]*';
my $MARKER = qr/(?<![A-Za-z0-9_])($VARIABLES|(?:re)?[Rr]uns?Alone|[Qq]uietMachine|requiresQuietMachine)(?![A-Za-z0-9_])/a;
my $VARIABLE_STRING = qr/"($VARIABLES)(?=["=])/a;
# A run-marker tag: a use in `.tags(...)` or a `@Tag` declaration.
my $TAG = qr/(?:\.tags\s*\([^)]*?\.|\@Tag\s+(?:static\s+)?(?:var|let)\s+)(quiet|alone|long|soak)(?![A-Za-z0-9_])/a;
# A `.timeLimit` trait and a condition trait, in the code view: the implicit member (`@Test(.timeLimit(...))`) or
# the member of a trait type (`TimeLimitTrait.timeLimit(...)`); a method of the same name on anything else is none.
# The captured name locates the finding, since the match itself may start on the line before.
my $TRAIT = qr/(?:(?<![A-Za-z0-9_)\]?!>])|(?<![A-Za-z0-9_])(?:Trait|SuiteTrait|TestTrait|TimeLimitTrait|ConditionTrait))\s*\./a;
my $TIME_LIMIT = qr/${TRAIT}\s*(timeLimit)\s*\(/a;
my $CONDITION = qr/${TRAIT}\s*(enabled|disabled)\s*\(\s*if\s*:/a;

# The serial flag of `cost` and of admission's serial pass, the one `--no-parallel` test.sh may hold.
my $COST_SERIAL = qr/^\s*COST_SERIAL=\(--no-parallel\)\s*$/;

# test_sh_findings($root): the findings of scripts/test.sh, or none when the root has no such file.
sub test_sh_findings {
    my ($root) = @_;
    my $content = Lint::slurp("$root/scripts/test.sh");
    return () unless defined $content;
    my @findings;
    my $place = '-';
    my $number = 0;
    for my $line (split /\n/, $content) {
        $number++;
        next if $line =~ /^\s*#/;
        if ($line =~ /^\s*([A-Za-z_][A-Za-z0-9_]*)\s*\(\)\s*\{/) { $place = $1 }
        elsif ($line =~ /^\s*([A-Za-z0-9_|-]+)\)/) { $place = $1 }
        my $code = $line;
        $code =~ s/(?:^|\s)#.*//;
        next unless $code =~ /(?<![A-Za-z0-9_-])--no-parallel(?![A-Za-z0-9_-])/;
        next if $line =~ $COST_SERIAL;
        push @findings, {
            text => Lint::finding('L21', 'scripts/test.sh', $number,
                "--no-parallel outside the serial flag of cost (COST_SERIAL): suites run at the default width, and only cost measures serially (docs/TESTING.md rule 6)"),
            path => 'scripts/test.sh', symbol => $place, phase => 1, key => $number,
        };
    }
    return @findings;
}

return {
    id => 'L21',
    bases => ['Tests'],
    lists => { allow => 1, debt => 1, folders => 0, owners => \@OWNERS },
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && Lint::SwiftText::is_test_code($rel) },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $code = Lint::SwiftText::code($file);
        my $full = Lint::SwiftText::full($file);
        my $text = Lint::SwiftText::text($file);
        my $string = $text->{text};
        my @findings;
        my $add = sub {
            my ($line, $symbol, $message) = @_;
            push @findings, { line => $line, order => scalar @findings, text => Lint::finding('L21', $rel, $line, $message), path => $rel, symbol => $symbol };
        };
        for my $index (0 .. $#$code) {
            my %seen;
            my @markers;
            push @markers, [$-[0], $1] while $full->[$index] =~ /$VARIABLE_STRING/g;
            push @markers, [$-[0], $1] while $code->[$index] =~ /$MARKER/g;
            for my $found (sort { $a->[0] <=> $b->[0] } @markers) {
                my $marker = $found->[1];
                next if $seen{$marker}++;
                my $message = $marker eq 'FABRIC_PROXY_PROFILE'
                    ? 'FABRIC_PROXY_PROFILE: whole-suite proxy profile sweeps do not exist; parameterise the test over ServerFace (docs/TESTING.md rule 7)'
                    : $marker eq 'MallocSpaceEfficient'
                    ? 'MallocSpaceEfficient picks an allocator mode for a footprint reading; gating tests assert exact counts (docs/TESTING.md rule 3)'
                    : "$marker marks a run that needs a quiet machine or to run alone; tests pass at any load and width (docs/TESTING.md rule 1)";
                $add->($index + 1, $marker, $message);
            }
        }
        for my $index (0 .. $#$code) {
            while ($code->[$index] =~ /$TAG/g) {
                $add->($index + 1, $1, "tag .$1 marks a run that needs a quiet machine, to run alone or for long; tests pass at any load and width (docs/TESTING.md rule 1)");
            }
        }
        while ($string =~ /$TIME_LIMIT/g) {
            my $at = $-[1];
            my $name = Lint::SwiftText::declaration_after($string, $at);
            $add->(Lint::SwiftText::line_of($text, $at), $name,
                ".timeLimit trait on $name: the runner's no-progress watchdog is the only hang guard (docs/TESTING.md section 2, Waiting)");
        }
        while ($string =~ /$CONDITION/g) {
            my ($at, $kind) = ($-[1], $1);
            my $name = Lint::SwiftText::declaration_after($string, $at);
            $add->(Lint::SwiftText::line_of($text, $at), $name,
                ".$kind(if:) on $name outside scripts/allow/L21.txt: an environment gate is allowed only for an opt-in suite, so every run runs the test (docs/TESTING.md section 3)");
        }
        @findings = sort { $a->{line} <=> $b->{line} || $a->{order} <=> $b->{order} } @findings;
        return (\@findings);
    },
    finish => sub {
        my ($context) = @_;
        my $changed = $context->{changed};
        return [] if $changed && !$changed->{'scripts/test.sh'};
        return [test_sh_findings($context->{root})];
    },
};
