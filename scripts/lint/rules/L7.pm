# L7 Concurrent work (BB 1.7): an async free or static function named parse, decode, decrypt, layout, measure or
# index is @concurrent or listed in scripts/concurrent-allowlist.txt (`<path>:<function> <reason>`).
package Lint::Rule::L7;

use strict;
use warnings;

my %listed;

my $FUNC = qr/func[ \t]+[A-Za-z_]/;
my $FREE = qr/^(package |public |internal |private |fileprivate |nonisolated |\@[A-Za-z]+ )*func /;
my $STATIC = qr/(^|[ \t])static[ \t]/;
my $ASYNC = qr/\)[^{]*[ \t]async([ \t{]|$)/;
my $HEAVY = qr/parse|decode|decrypt|layout|measure|index/;

return {
    id => 'L7',
    bases => ['Sources'],
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Sources/} },
    prepare => sub {
        my ($context) = @_;
        %listed = ();
        open(my $fh, '<', "$context->{root}/scripts/concurrent-allowlist.txt") or return;
        while (my $entry = <$fh>) {
            chomp $entry;
            $entry =~ s/#.*//s;
            my @parts = split /[ \t]+/, $entry;
            $listed{ $parts[0] } = 1 if defined $parts[0] && $parts[0] ne '' && defined $parts[1] && $parts[1] ne '';
        }
        close $fh;
    },
    scan => sub {
        my ($file) = @_;
        my $lines = $file->code;
        my @findings;
        for my $i (0 .. $#$lines) {
            my $line = $lines->[$i];
            next unless $line =~ $FUNC;
            my $free = $line =~ $FREE;
            my $static = $line =~ $STATIC;
            next unless $free || $static;
            my $signature = '';
            for (my $j = $i; $j <= $#$lines && $j < $i + 8; $j++) {
                $signature .= " $lines->[$j]";
                last if $lines->[$j] =~ /\{/;
            }
            next unless $signature =~ $ASYNC;
            my $name = $line;
            $name =~ s/^.*func[ \t]+//s;
            $name =~ s/[^A-Za-z0-9_].*$//s;
            next unless lc($name) =~ $HEAVY;
            next if $line =~ /\@concurrent/ || ($i > 0 && $lines->[$i - 1] =~ /\@concurrent/) || ($i > 1 && $lines->[$i - 2] =~ /\@concurrent/);
            next if $listed{ $file->rel . ":$name" };
            push @findings, { text => Lint::finding('L7', $file->rel, $i + 1,
                "async function $name must be \@concurrent or listed in scripts/concurrent-allowlist.txt with a reason") };
        }
        return (\@findings);
    },
};
