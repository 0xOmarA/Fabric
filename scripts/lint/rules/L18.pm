# L18 Real time in Sources (docs/TESTING.md sections 2 and 3, BB 1.7): outside the clock adapters and the
# composition roots that choose the system clock (scripts/allow/L18.txt), no Swift file under Sources/ sleeps, reads
# or constructs a real clock, takes `TimeSource.system`, gives a parameter or property a real clock as its default
# (`= ContinuousClock()`, `TimeSource = .system`), schedules on the real clock or waits with a real timeout. Every
# component takes its time from the injected TimeSource or OpenedClock. `Date()` stays L4's. The patterns are
# Lint::RealTime's; each finding carries its file and the class of the call as its symbol, and the migration debt
# scripts/debt/L18.txt only shrinks (`lint.sh --gate`).
package Lint::Rule::L18;

use strict;
use warnings;
use Lint::RealTime;

my @CHECKS = @Lint::RealTime::SWIFT_CHECKS;

# message($symbol): the message of a finding of one class of call.
sub message {
    my ($symbol) = @_;
    return "real time in Sources ($symbol); take time from the injected TimeSource or OpenedClock, or list a clock adapter or composition root in scripts/allow/L18.txt (docs/TESTING.md 2)";
}

# The run-17 packages that own this rule's migration debt, the clock packages by module (the owners of L23): each debt
# reason starts with one of them and a colon (`path:<class>#<n>  # <OWNER>: what`), so `scripts/lint.sh --debt-owner
# <OWNER>` lists what a package still has to convert. C-DONE accepts no other owner of Sources debt.
our @OWNERS = qw(C-NET C-SYNC C-RT-A C-RT-B C-WORK-STORE C-ACCOUNT-E2EE C-MEDIA-VOIP-NOTIFY C-UI C-APP C-AGENT H-CLOCK);

return {
    id => 'L18',
    bases => ['Sources'],
    lists => { allow => 1, debt => 1, folders => 0, owners => \@OWNERS },
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Sources/} },
    scan => sub {
        my ($file) = @_;
        return (Lint::RealTime::swift_findings('L18', $file, \@CHECKS, \&message));
    },
};
