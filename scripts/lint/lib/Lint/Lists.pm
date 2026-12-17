# Path lists apply to an entire file or subtree. A named exception
# applies only to its own declaration and requires a recorded reason.
package Lint::Lists;

use strict;
use warnings;

# path_list($file): the entries of an old-style path list as { exact => {path => 1}, folders => [prefix...] }; a
# missing file is an empty list. Each line loses everything from its first `#` and its surrounding blanks.
sub path_list {
    my ($file) = @_;
    my %list = (exact => {}, folders => []);
    open(my $fh, '<', $file) or return \%list;
    while (my $entry = <$fh>) {
        chomp $entry;
        $entry =~ s/#.*//s;
        $entry =~ s/^[\t\n\x0b\f\r ]+//;
        $entry =~ s/[\t\n\x0b\f\r ]+$//;
        next if $entry eq '';
        if ($entry =~ m{/$}) { push @{ $list{folders} }, $entry } else { $list{exact}{$entry} = 1 }
    }
    close $fh;
    return \%list;
}

# in_path_list($list, $rel): whether a path list allows the repository-relative path.
sub in_path_list {
    my ($list, $rel) = @_;
    return 1 if $list->{exact}{$rel};
    for my $prefix (@{ $list->{folders} }) {
        return 1 if substr($rel, 0, length $prefix) eq $prefix;
    }
    return 0;
}

# entry_list($root, $relfile): named exceptions, in file order, each as
# { line, path, symbol (or undef), key (`path` or `path:symbol`), folder, reason (or undef), file }. A missing
# file is an empty list.
sub entry_list {
    my ($root, $relfile) = @_;
    my @entries;
    open(my $fh, '<', "$root/$relfile") or return \@entries;
    my $number = 0;
    while (my $line = <$fh>) {
        $number++;
        chomp $line;
        next if $line =~ /^[\t ]*(#|$)/;
        my ($entry, $reason) = ($line, undef);
        if ($line =~ /^(.*?)[\t ]+#[\t ]*(.*?)[\t ]*$/) {
            ($entry, $reason) = ($1, $2);
            $reason = undef if $reason eq '';
        }
        $entry =~ s/^[\t ]+//;
        $entry =~ s/[\t ]+$//;
        my ($path, $symbol) = $entry =~ /^([^:]*)(?::(.*))?$/;
        push @entries, {
            line => $number, path => $path, symbol => (defined $symbol && $symbol ne '' ? $symbol : undef),
            key => $entry, folder => ($path =~ m{/$} ? 1 : 0), reason => $reason, file => $relfile,
        };
    }
    close $fh;
    return \@entries;
}

# entry_matches($entry, $path, $symbol): whether an entry lifts a finding at `path` carrying `symbol`. A folder
# entry matches every path below it; an entry without a symbol matches every symbol of its path.
sub entry_matches {
    my ($entry, $path, $symbol) = @_;
    if ($entry->{folder}) {
        return 0 unless substr($path, 0, length $entry->{path}) eq $entry->{path};
    } else {
        return 0 unless $path eq $entry->{path};
    }
    return 1 unless defined $entry->{symbol};
    return defined $symbol && $symbol eq $entry->{symbol} ? 1 : 0;
}

1;
