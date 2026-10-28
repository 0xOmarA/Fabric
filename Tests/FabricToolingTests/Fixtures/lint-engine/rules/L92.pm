# Fixture rule of LintTemporaryFolderTests: a finding on line 1 of every Sources file, and, when the environment
# names a log in LINT_FIXTURE_SWEEP_LOG, a concurrent run's sweep at every step of the engine's deletion of its run
# folder. After each removed entry it takes .runs.lock and sweeps lint-tmp exactly as a starting run of
# scripts/lint.sh does (Lint::RunFolder::sweep), then logs `<entry> kept` or `<entry> gone` by whether the run folder
# survived the sweep. So the test sees, without any timing, which step left the folder open to a sweep and whether
# the run still ends with its own status.
package Lint::Rule::L92;

use strict;
use warnings;
use Fcntl qw(:flock);

return {
    id => 'L92',
    bases => ['Sources'],
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Sources/} },
    prepare => sub {
        my ($context) = @_;
        my $log = $ENV{LINT_FIXTURE_SWEEP_LOG};
        return unless defined $log;
        my $work = $context->{work};
        (my $lint_tmp = $work) =~ s{/[^/]+/?$}{};
        $Lint::RunFolder::AFTER_REMOVAL = sub {
            my ($entry) = @_;
            open(my $runs, '>>', "$lint_tmp/.runs.lock") or die "cannot open $lint_tmp/.runs.lock: $!";
            flock($runs, LOCK_EX) or die "cannot lock $lint_tmp/.runs.lock: $!";
            Lint::RunFolder::sweep($lint_tmp);
            close $runs;
            open(my $out, '>>', $log) or die "cannot open $log: $!";
            print {$out} $entry, (-d $work ? ' kept' : ' gone'), "\n";
            close $out;
        };
    },
    scan => sub {
        my ($file) = @_;
        return ([{ text => Lint::finding('L92', $file->rel, 1, 'fixture finding'), path => $file->rel }]);
    },
};
