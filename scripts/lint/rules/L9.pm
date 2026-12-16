# L9 Swift Testing already identifies a test with @Test. Keep the redundant test prefix out of its name.
package Lint::Rule::L9;

use strict;
use warnings;
use Lint::SwiftText;

return {
    id => 'L9',
    bases => ['Tests'],
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Tests/} },
    scan => sub {
        my ($file) = @_;
        my $lines = Lint::SwiftText::code($file);
        my @findings;
        my $test;
        for my $index (0 .. $#$lines) {
            my $code = $lines->[$index];
            $test = $index + 1 if $code =~ /^\s*\@Test\b/;
            next unless $test && $code =~ /\bfunc\s+(\w+)/;
            my $name = $1;
            push @findings, { text => Lint::finding('L9', $file->rel, $test, "test name $name starts with test") }
                if $name =~ /^test/;
            undef $test;
        }
        return (\@findings);
    },
};
