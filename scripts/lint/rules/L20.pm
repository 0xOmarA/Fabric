# L20 Measurement in gating tests (BB 1.7; docs/TESTING.md rules 3 and 4, section 3): leaks and growth are checked
# by exact counts and performance by deterministic work counts, so test code (Tests/ and the test-support targets of
# Lint::SwiftText) neither reads a footprint, the heap or rusage nor times itself with a stopwatch, and no suite is
# named for a budget, a soak, a footprint or a long run. Wall-clock and memory figures belong to `*ReportTests`
# suites (whose files are named after them, `<Name>ReportTests.swift`) and to FabricBench (Sources/FabricBench,
# Tests/FabricBenchTests), which `scripts/test.sh report` runs and which never fail on a number.
#
# Each finding's symbol is the API or suite it names, so an allowlist or debt entry lifts one API (or one suite) of
# one file, and the debt ratchet refuses a new API in a file as well as a new file.
package Lint::Rule::L20;

use strict;
use warnings;
use Lint::SwiftText;

# The packages that may own L20 debt (lint --debt-owner): the rewrites, report moves and deletions of the
# measurement suites (docs/PLAN, run-17 packages).
my @OWNERS = qw(C-AGENT I-HARNESS I-PAGINATION-REPAIR I-QUIRKS LK-STREAMING P-BENCH-REPORT P-LATENCY-UI
    P-STORE-COUNTS S-IDLE-RESIDUE S-PORT-REST S-REAL-PROCESS U-APP-SCENE U-NOTIFY U-PRES U-RT-STORE U-SEARCH-STORE
    U-SYNC-ENGINE U-SYNC-MODEL U-SYNC-RECEIPTS-ADMIN U-WORK);

# Footprint, heap and rusage readings: the system calls and their fields, the measuring tools, and the types that
# wrap them (any type or member whose name says Footprint, OwnHeap, heapInUse). Matched in code outside comments
# and string literals; the tools at the start of a string literal, where an executable path or a command line names
# them.
my $FOOTPRINT = qr/(?<![A-Za-z0-9_])((?:[A-Za-z0-9_]*Footprint[A-Za-z0-9_]*)|phys_footprint|OwnHeap|heapInUse|proc_pid_rusage|getrusage|rusage_info_[A-Za-z0-9_]*|RUSAGE_[A-Z0-9_]+|ri_[a-z_]+|task_info|mach_task_basic_info|task_vm_info[A-Za-z0-9_]*|TASK_VM_INFO[A-Z0-9_]*|resident_size|malloc_zone_statistics|malloc_statistics_t|mstats|mallinfo)(?![A-Za-z0-9_])/a;
my $TOOL = qr{"(/usr/bin/(?:footprint|vmmap|heap|leaks))(?![A-Za-z0-9_])}a;
# Stopwatch timing: the diagnostics stopwatch of FabricCore and a clock's `measure { ... }`.
my $STOPWATCH = qr/(?<![A-Za-z0-9_])(Stopwatch)(?![A-Za-z0-9_])|\.\s*(measure)\s*(?:\{|\(\s*\{)/a;
# A suite named for a budget, a soak or a footprint, or a long run: a type whose name ends in Tests and says Budget,
# Soak or Footprint, or ends in LongTests (a report suite, `...ReportTests`, is not one).
my $SUITE = qr/(?<![A-Za-z0-9_.])(?:struct|class|enum|actor|extension)\s+([A-Za-z_][A-Za-z0-9_]*)/a;

# exempt($rel): whether a path is report or benchmark code, where measurement is the point.
sub exempt {
    my ($rel) = @_;
    return 1 if $rel =~ m{^Tests/FabricBenchTests/} || $rel =~ m{^Sources/FabricBench/};
    return $rel =~ m{(?:^|/)[A-Za-z0-9_+]*ReportTests\.swift\z} ? 1 : 0;
}

# measurement_suite($name): whether a type name is a budget, soak, footprint or long suite.
sub measurement_suite {
    my ($name) = @_;
    return 0 if $name =~ /ReportTests\z/;
    return 1 if $name =~ /LongTests\z/;
    return $name =~ /Tests\z/ && $name =~ /Budget|Soak|Footprint/ ? 1 : 0;
}

return {
    id => 'L20',
    bases => ['Tests'],
    lists => { allow => 1, debt => 1, folders => 0, owners => \@OWNERS },
    wants => sub {
        my ($rel, $kind) = @_;
        return $kind eq 'swift' && Lint::SwiftText::is_test_code($rel) && !exempt($rel);
    },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $code = Lint::SwiftText::code($file);
        my $full = Lint::SwiftText::full($file);
        my @findings;
        my $add = sub {
            my ($line, $symbol, $message) = @_;
            push @findings, { text => Lint::finding('L20', $rel, $line, $message), path => $rel, symbol => $symbol };
        };
        for my $index (0 .. $#$code) {
            my $line = $index + 1;
            my %seen;
            while ($code->[$index] =~ /$SUITE/g) {
                my $name = $1;
                next unless measurement_suite($name);
                $seen{$name} = 1;
                $add->($line, $name, "suite $name is named for a budget, soak, footprint or long run; gating tests assert exact counts (docs/TESTING.md rules 3 and 4), and measurements go to a *ReportTests suite or FabricBench");
            }
            while ($code->[$index] =~ /$FOOTPRINT/g) {
                my $name = $1;
                next if $seen{$name}++;
                $add->($line, $name, "$name reads a footprint, the heap or rusage in test code; assert an exact count instead (docs/TESTING.md rule 3), or report the reading from a *ReportTests suite or FabricBench");
            }
            while ($full->[$index] =~ /$TOOL/g) {
                my $name = $1;
                next if $seen{$name}++;
                $add->($line, $name, "$name measures a process from test code; assert an exact count instead (docs/TESTING.md rule 3), or report the reading from a *ReportTests suite or FabricBench");
            }
            while ($code->[$index] =~ /$STOPWATCH/g) {
                my $name = $1 // $2;
                next if $seen{$name}++;
                $add->($line, $name, "$name times test code; assert a deterministic work count instead (docs/TESTING.md rule 4), or report the time from a *ReportTests suite or FabricBench");
            }
        }
        return (\@findings);
    },
};
