# The run folders of scripts/lint.sh under <own root>/.build/lint-tmp (BB 1.7). A folder is in use while its
# run.lock is flocked: lint.sh locks it on descriptor 7 before the engine starts, and the engine and every tool it
# starts inherit that descriptor. The sweep of every new run deletes each folder whose run.lock can be taken and each
# folder without one (half made by a killed run), so a run that ends must keep its run.lock until the rest of its
# folder is gone: a sweep that came while the run still deleted would otherwise see a folder without a lock and
# delete it at the same time. Both deletions tolerate entries that vanish under them, since the other may have taken
# them first; neither ever dies, so the end of a run never changes its exit status.
package Lint::RunFolder;

use strict;
use warnings;
use Errno qw(ENOENT);
use Fcntl qw(:flock);

# A test seam: when set, remove_run_folder calls it with the folder-relative path of each entry it has just removed
# (the folder itself excluded). Only the fixture rules of lint's tests set it, to sweep the lint-tmp folder at every
# step of the deletion as a concurrent run's sweep could; production never sets it.
our $AFTER_REMOVAL;

# remove_run_folder($folder): deletes the folder of the run that is ending. Every entry goes before run.lock, and
# run.lock before the folder, so a concurrent sweep keeps the folder until only its lock is left.
sub remove_run_folder {
    my ($folder) = @_;
    for my $entry (grep { $_ ne 'run.lock' } entries($folder)) {
        remove_entry($folder, $entry, $AFTER_REMOVAL);
    }
    remove_entry($folder, 'run.lock', $AFTER_REMOVAL);
    remove_path($folder, 'directory');
    return;
}

# sweep($root): deletes every run-* folder of $root whose run.lock can be taken, and every one without a run.lock,
# which a run killed while it made the folder left behind. The caller holds $root/.runs.lock, so no run is making a
# folder while the sweep looks.
sub sweep {
    my ($root) = @_;
    for my $run (grep { /^run-/ && -d "$root/$_" } entries($root)) {
        # The lock taken here is held until the folder is gone, so nothing can take the folder up meanwhile.
        my $lock;
        if (open($lock, '<', "$root/$run/run.lock")) {
            next unless flock($lock, LOCK_EX | LOCK_NB);
        }
        remove_entry($root, $run, undef);
    }
    return;
}

# entries($folder): the names in a folder, without . and ..; none when it cannot be listed (it may be gone already).
sub entries {
    my ($folder) = @_;
    opendir(my $listing, $folder) or return ();
    my @names = grep { $_ ne '.' && $_ ne '..' } readdir $listing;
    closedir $listing;
    return sort @names;
}

# remove_entry($base, $relative, $observer): deletes $base/$relative, a folder depth first, without following
# links and without changing the working directory, then reports $relative to the observer when there is one.
sub remove_entry {
    my ($base, $relative, $observer) = @_;
    my $path = "$base/$relative";
    if (!-l $path && -d _) {
        remove_entry($base, "$relative/$_", $observer) for entries($path);
        remove_path($path, 'directory');
    }
    else {
        remove_path($path, 'file');
    }
    $observer->($relative) if $observer;
    return;
}

# remove_path($path, $kind): unlinks a file or removes an empty directory. An entry that is already gone is what
# the deletion wanted; any other failure is reported on stderr and leaves the entry for the next run's sweep.
sub remove_path {
    my ($path, $kind) = @_;
    my $removed = $kind eq 'directory' ? rmdir($path) : unlink($path);
    print STDERR "lint: cannot delete $path: $!\n" unless $removed || $! == ENOENT;
    return;
}

1;
