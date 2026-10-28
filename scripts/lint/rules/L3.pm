# L3 Optional returns (BB 5.5): in Repositories, Credentials, Capabilities and CryptoState folders, no package
# function returns an Optional; a domain case says why a value is missing.
package Lint::Rule::L3;

use strict;
use warnings;

my $FOLDERS = qr{/(?:Repositories|Credentials|Capabilities|CryptoState)/};
my $START = Lint::pattern('(^|[[:space:]])package[[:space:]].*func[[:space:]]');

# The return type of a collected signature ends in a single `?`.
sub returns_optional {
    my ($signature) = @_;
    return 0 unless $signature =~ /->/;
    my $returned = $signature;
    $returned =~ s/^.*->//s;
    $returned =~ s/\{.*$//s;
    $returned =~ s/[\t\n\x0b\f\r ]+where[\t\n\x0b\f\r ].*$//s;
    $returned =~ s/[\t\n\x0b\f\r ]+$//;
    return $returned =~ /\?$/ && $returned !~ /\?\?$/ ? 1 : 0;
}

return {
    id => 'L3',
    bases => ['Sources'],
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Sources/} },
    scan => sub {
        my ($file) = @_;
        return ([]) unless $file->rel =~ $FOLDERS;
        my $code = $file->code;
        my @findings;
        my ($collecting, $signature, $start, $depth) = (0, '', 0, 0);
        for my $index (0 .. $#$code) {
            my $line = $code->[$index];
            if (!$collecting && $line =~ $START) {
                ($collecting, $signature, $start, $depth) = (1, '', $index + 1, 0);
            }
            next unless $collecting;
            $signature .= " $line";
            $depth += ($line =~ tr/(//) - ($line =~ tr/)//);
            if ($depth <= 0) {
                push @findings, { text => Lint::finding('L3', $file->rel, $start,
                    'package func returns an Optional, use a domain case (BB 5.5)') } if returns_optional($signature);
                $collecting = 0;
            }
        }
        return (\@findings);
    },
};
