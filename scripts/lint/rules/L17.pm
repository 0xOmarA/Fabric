# L17 Real time in test code (docs/TESTING.md sections 2 and 3, BB 1.7): no Swift file under Tests/ sleeps, reads or
# constructs a real clock, reads the wall clock (`Date()`), schedules on the real clock (`asyncAfter`, `Timer`,
# `RunLoop.run(until:)`) or waits with a real timeout (`.wait(timeout:)`). Tests drive time through a
# ManualTimeSource they advance. The patterns are Lint::RealTime's; each finding carries its file and the class of
# the call as its symbol, so scripts/allow/L17.txt and the migration debt scripts/debt/L17.txt lift one class in one
# file, and `lint.sh --gate` refuses a debt entry develop does not have.
package Lint::Rule::L17;

use strict;
use warnings;
use Lint::RealTime;

my @CHECKS = (@Lint::RealTime::SWIFT_CHECKS, @Lint::RealTime::TEST_ONLY_CHECKS);

# message($symbol): the message of a finding of one class of call.
sub message {
    my ($symbol) = @_;
    return "real time in test code ($symbol); drive time through a ManualTimeSource the test advances (docs/TESTING.md 2)";
}

# The run-17 packages that own this rule's migration debt: each debt reason starts with one of them and a colon
# (`path:<class>#<n>  # <OWNER>: what`), so `scripts/lint.sh --debt-owner <OWNER>` lists what a package still has to
# convert.
our @OWNERS = qw(
    C-AGENT C-APP C-NET C-RT-B C-SYNC CR-JOBS CR-PARITY I-E2EE I-FIXTURES I-GUEST I-HARNESS
    I-PAGINATION-REPAIR I-QUIRKS I-SEND-DOCS I-SYNC-ENGINE I-VERIFICATION LK-STREAMING P-LATENCY-UI
    P-STORE-COUNTS S-CALLS S-IDLE-RESIDUE S-REAL-PROCESS U-ACCOUNT U-APP-SCENE U-APP-WINDOW U-MISC
    U-NOTIFY U-PRES U-RT-STORE U-RT-UNIT U-SEARCH-STORE U-SYNC-ENGINE U-SYNC-MODEL U-SYNC-RECEIPTS-ADMIN
    U-SYNC-SEND U-UI-GALLERY U-UI-SURFACE U-UI-WAITS U-WORK
);

return {
    id => 'L17',
    bases => ['Tests'],
    lists => { allow => 1, debt => 1, folders => 0, owners => \@OWNERS },
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Tests/} },
    scan => sub {
        my ($file) = @_;
        return (Lint::RealTime::swift_findings('L17', $file, \@CHECKS, \&message));
    },
};
