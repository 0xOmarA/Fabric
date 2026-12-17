#!/usr/bin/perl
# Check the files that can expose account data, affect the host or bypass consent.
# Only this checkout supplies executable rules, including for fixture runs.
use strict;
use warnings;
use FindBin;
use lib "$FindBin::RealBin/lib";
use Lint::Views;
use Lint::Lists;
use File::Find qw(find);

package Lint;

# The checked root and the run context, set by the engine before any rule runs.
our $ROOT;

# finding($rule, $path, $line, $message): the text of one finding, `L<n> <path>:<line>: <message>`.
sub finding {
    my ($rule, $path, $line, $message) = @_;
    return "$rule $path:$line: $message";
}

# hits(\@lines, $regex): the 1-based numbers of the lines that match.
sub hits {
    my ($lines, $regex) = @_;
    my @numbers;
    for my $index (0 .. $#$lines) {
        push @numbers, $index + 1 if $lines->[$index] =~ $regex;
    }
    return @numbers;
}

# pattern($ere): a POSIX extended regular expression of the former grep calls as a Perl regex. ASCII semantics
# (/a), bytes in and out; every pattern of the rules is written so Perl reads it as grep -E did.
sub pattern {
    my ($ere) = @_;
    return qr/$ere/a;
}

# slurp($path): the bytes of a file, or undef when it cannot be read.
sub slurp {
    my ($path) = @_;
    open(my $fh, '<:raw', $path) or return undef;
    local $/;
    my $content = <$fh>;
    close $fh;
    return defined $content ? $content : '';
}

# path_list($name): the old-style path list scripts/<name> of the checked root, read once per run.
my %path_lists;
sub path_list {
    my ($name) = @_;
    $path_lists{$name} //= Lint::Lists::path_list("$Lint::ROOT/scripts/$name");
    return $path_lists{$name};
}

package Lint::File;

sub new { my ($class, %fields) = @_; return bless {%fields}, $class }
sub rel { $_[0]{rel} }
sub kind { $_[0]{kind} }
sub lines { $_[0]{lines} }
sub code { $_[0]{code} //= Lint::Views::code_lines($_[0]{lines}) }
sub nostr { $_[0]{nostr} //= Lint::Views::nostr_lines($_[0]->code) }
sub swift { $_[0]{swift} //= Lint::Views::split_lines($_[0]{lines}) }

package main;
my ($root, $selected, $skipped) = @ARGV;
$Lint::ROOT = $root;
my %known = map { $_ => 1 } qw(L4 L5 L12 L14 L25 L27 L30 L32 L33 L36 L40 L41 L44 L45 L47 L48 L49);
if ($root eq '--list-rules') {
    print "$_\n" for sort { substr($a, 1) <=> substr($b, 1) } keys %known;
    exit 0;
}
my %wanted = $selected eq 'all' ? %known : map { $_ => 1 } split /,/, $selected;
for my $id (keys %wanted, split /,/, $skipped) {
    next if $known{$id};
    print STDERR "lint: unknown rule $id\n";
    exit 64;
}
delete @wanted{split /,/, $skipped};
# The shell runs the compiler check on the built modules.
delete $wanted{L49};
my @rules = map {
    my $rule = do "$FindBin::RealBin/rules/$_.pm";
    die "Cannot load $_: $@ $!" unless $rule && $rule->{id} eq $_;
    $rule
} sort keys %wanted;
exit 0 unless @rules;

my %context = (root => $root, error => sub { die "lint: @_\n" });
my (%reports, %facts);
for my $rule (@rules) {
    $rule->{prepare}->(\%context) if $rule->{prepare};
}

chdir $root or die "Cannot open $root: $!";
my @files;
find({no_chdir => 1, wanted => sub {
    if (-d $_) {
        $File::Find::prune = 1 if m{/(Fixtures|__pycache__)$};
        return;
    }
    push @files, $_ if -f $_ && !-l $_ && /\.(swift|py|sh|c|m|applescript|scpt)$/;
}}, grep { -d $_ } qw(Sources Tests scripts));
die "No source files in $root\n" unless @files;

for my $path (sort @files) {
    my ($kind) = $path =~ /\.([a-z]+)$/;
    my @checks = grep { $_->{wants}->($path, $kind) } @rules;
    next unless @checks;
    my $source = Lint::slurp($path) // die "Cannot read $path: $!";
    my @lines = split /\n/, $source, -1;
    pop @lines if @lines && $lines[-1] eq '';
    my $file = Lint::File->new(rel => $path, kind => $kind, lines => \@lines);
    for my $rule (@checks) {
        my ($found, $fact) = $rule->{scan}->($file, \%context);
        push @{$reports{$rule->{id}}}, @$found if $found;
        push @{$facts{$rule->{id}}}, [$path, $fact] if defined $fact;
    }
}

my $failed = 0;
for my $rule (@rules) {
    my $id = $rule->{id};
    my @found = @{$reports{$id} // []};
    if ($rule->{finish}) {
        $context{facts} = $facts{$id} // [];
        push @found, @{$rule->{finish}->(\%context)};
    }
    my $allow = $rule->{allow} ? Lint::Lists::entry_list($root, "scripts/allow/$id.txt") : [];
    for my $finding (@found) {
        if (defined $finding->{path}) {
            my @matched = grep { Lint::Lists::entry_matches($_, $finding->{path}, $finding->{symbol}) } @$allow;
            $_->{used} = 1 for @matched;
            next if @matched;
        }
        print "$finding->{text}\n";
        $failed = 1;
    }
    for my $entry (@$allow) {
        next if $entry->{used} && $entry->{reason} && !$entry->{folder};
        print "$id $entry->{file}:$entry->{line}: expected a specific exception with a reason and a matching finding\n";
        $failed = 1;
    }
}
exit $failed;
