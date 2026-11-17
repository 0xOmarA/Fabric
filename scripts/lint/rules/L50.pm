# L50 Moved test folders: no Swift file under a folder that scripts/moved-test-folders.txt lists as moved (`old  new`
# per line; `#` starts a comment). A file a branch adds where a folder used to be would compile in the folder's old
# target, or in none, so its tests would run in the wrong bundle or silently not at all; the finding names where it
# belongs. scripts/split-sync-tests.py writes the list when it moves folders of a test target. Without the list the
# rule finds nothing. A per-file rule, so `--changed` sees the file a branch added.
package Lint::Rule::L50;

use strict;
use warnings;

# moved(): old folder => new folder, read once per run from the checked root's scripts/moved-test-folders.txt.
my $moved;
sub moved {
    return $moved if defined $moved;
    $moved = {};
    my $text = Lint::slurp("$Lint::ROOT/scripts/moved-test-folders.txt") // '';
    for my $line (split /\n/, $text) {
        $line =~ s/#.*//;
        my ($old, $new) = split ' ', $line;
        next unless defined $new;
        s{/+\z}{} for $old, $new;
        $moved->{$old} = $new;
    }
    return $moved;
}

return {
    id => 'L50',
    bases => ['Tests'],
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Tests/} },
    prepare => sub { moved() },
    scan => sub {
        my ($file) = @_;
        my $map = moved();
        for my $old (sort keys %$map) {
            next unless index($file->rel, "$old/") == 0;
            my $rest = substr($file->rel, length($old) + 1);
            return ([{ text => Lint::finding('L50', $file->rel, 1,
                "$old moved to $map->{$old} (scripts/moved-test-folders.txt): move this file to $map->{$old}/$rest") }]);
        }
        return ([]);
    },
};
