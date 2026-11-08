# The lists that lift lint findings (BB 1.7; docs/TESTING.md section 3). Two generations exist:
#
# - Path lists of the rules before run-17 (scripts/reveal-allowlist.txt, task-roots.txt, ...): one repository-relative
#   path per line, an entry ending in `/` allows a folder, `#` starts a comment. Their reasons stand in comment
#   lines, and an entry that matches nothing is silently kept; the engine reads them as the old script did, so its
#   findings stay byte-identical.
# - Allowlists scripts/allow/<rule>.txt and migration debt scripts/debt/<rule>.txt of the rules that declare them:
#   one entry per line, `path[:symbol]  # reason`. A missing reason, a stale entry (it lifts no finding) and, with
#   `--gate`, a debt entry the base revision does not have are findings of the rule, so allowlists stay reviewed and
#   debt only shrinks. A rule that declares owners wants each debt reason to start with its owning package
#   (`path  # C-NET: why`), so `scripts/lint.sh --debt-owner <package>` lists what a package still has to convert.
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

# entry_list($root, $relfile): the entries of an allowlist or debt file of the new format, in file order, each as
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

# entry_owner($entry): the package that owns a debt entry, named first in its reason (`path  # C-NET: why`), or undef
# when the reason does not start with a package name and a colon. A package name is upper-case words joined by `-`.
sub entry_owner {
    my ($entry) = @_;
    return undef unless defined $entry->{reason};
    return $entry->{reason} =~ /^([A-Z][A-Z0-9]*(?:-[A-Z0-9]+)*):(?:[\t ]|$)/ ? $1 : undef;
}

# entry_keys($text): the set of entry keys of a list's text (used for the base revision's debt in `--gate`).
sub entry_keys {
    my ($text) = @_;
    my %keys;
    for my $line (split /\n/, $text) {
        next if $line =~ /^[\t ]*(#|$)/;
        my $entry = $line;
        $entry =~ s/[\t ]+#.*$//s;
        $entry =~ s/^[\t ]+//;
        $entry =~ s/[\t ]+$//;
        $keys{$entry} = 1;
    }
    return \%keys;
}

1;
