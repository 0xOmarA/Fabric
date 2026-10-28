# L8 Task roots (BB 6.4): `Task { }` and `Task.detached` start only in the root files of scripts/task-roots.txt.
package Lint::Rule::L8;

use strict;
use warnings;

my $TASK = Lint::pattern('(^|[^A-Za-z0-9_.])Task(<[^>{]*>)?(\([^)]*\))?[[:space:]]*\{|Task\.detached');

return {
    id => 'L8',
    bases => ['Sources'],
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Sources/} },
    prepare => sub { Lint::path_list('task-roots.txt') },
    scan => sub {
        my ($file) = @_;
        return ([]) if Lint::Lists::in_path_list(Lint::path_list('task-roots.txt'), $file->rel);
        return ([map { { text => Lint::finding('L8', $file->rel, $_, 'Task root outside scripts/task-roots.txt (BB 6.4)') } }
            Lint::hits($file->nostr, $TASK)]);
    },
};
