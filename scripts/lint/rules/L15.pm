# L15 Dispatch (BB G8, 1.4.1): Sources/Fabric holds exactly main.swift, identical to scripts/templates/main.swift.
package Lint::Rule::L15;

use strict;
use warnings;

# entries($folder, $prefix, \@out): every entry below a folder (files, folders, links, hidden ones), as find(1)
# lists them without following links.
sub entries {
    my ($folder, $prefix, $out) = @_;
    opendir(my $dh, $folder) or return 0;
    my @names = grep { $_ ne '.' && $_ ne '..' } readdir $dh;
    closedir $dh;
    for my $name (@names) {
        push @$out, "$prefix$name";
        if (!-l "$folder/$name" && -d _) { entries("$folder/$name", "$prefix$name/", $out) or return 0 }
    }
    return 1;
}

return {
    id => 'L15',
    finish => sub {
        my ($context) = @_;
        my $root = $context->{root};
        my $dir = "$root/Sources/Fabric";
        my $finding = sub { return { key => $_[0], text => Lint::finding('L15', $_[1], 1, $_[2]) } };
        return [$finding->(0, 'Sources/Fabric', 'Sources/Fabric does not exist')] unless -d $dir;
        my @findings;
        my @listed;
        if (!entries($dir, '', \@listed)) {
            $context->{error}->("cannot list $dir");
            return [];
        }
        my $entries = join('', map { "./$_ " } sort @listed);
        push @findings, $finding->(0, 'Sources/Fabric', "Sources/Fabric must contain exactly main.swift, found: $entries")
            unless $entries eq './main.swift ';
        my $template = "$root/scripts/templates/main.swift";
        if (!-f $template) {
            push @findings, $finding->(1, 'scripts/templates/main.swift', 'the dispatch template is missing');
        } elsif (!-f "$dir/main.swift") {
            push @findings, $finding->(1, 'Sources/Fabric/main.swift', 'differs from scripts/templates/main.swift (BB G8, 1.4.1)');
        } else {
            my ($expected, $actual) = (Lint::slurp($template), Lint::slurp("$dir/main.swift"));
            if (!defined $expected || !defined $actual) {
                $context->{error}->('cannot compare Sources/Fabric/main.swift with its template');
            } elsif ($expected ne $actual) {
                push @findings, $finding->(1, 'Sources/Fabric/main.swift', 'differs from scripts/templates/main.swift (BB G8, 1.4.1)');
            }
        }
        return \@findings;
    },
};
