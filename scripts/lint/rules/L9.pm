# L9 Test shape (BB 1.5): every @Test body holds exactly the comments // Arrange, // Act, // Assert in that order,
# and no test name starts with `test`.
package Lint::Rule::L9;

use strict;
use warnings;

my $TEST = qr/^[ \t]*\@Test([ \t(]|$)/;
my $FUNC = qr/func[ \t]+[A-Za-z_]/;

return {
    id => 'L9',
    bases => ['Tests'],
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Tests/} },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $stripped = $file->stripped;
        my @findings;
        my ($state, $test_line, $name, $depth, $opened, @comments) = (0, 0, '', 0, 0);
        my $fail = sub { push @findings, { text => Lint::finding('L9', $rel, $test_line, $_[0]) } };
        for my $index (0 .. $#$stripped) {
            my $code = $stripped->[$index];
            if ($state == 0) {
                next unless $code =~ $TEST;
                ($state, $test_line) = (1, $index + 1);
            }
            if ($state == 1) {
                next unless $code =~ $FUNC;
                $name = $code;
                $name =~ s/^.*func[ \t]+//s;
                $name =~ s/[^A-Za-z0-9_].*$//s;
                $fail->("test name $name starts with test") if $name =~ /^test/;
                ($state, $depth, $opened, @comments) = (2, 0, 0);
            }
            my $comment = '';
            my $at = index($code, '//');
            if ($at >= 0) {
                $comment = substr($code, $at);
                $code = substr($code, 0, $at);
            }
            if ($opened && $comment ne '') {
                $comment =~ s/[ \t]+$//;
                push @comments, $comment;
            }
            my $opens = ($code =~ tr/{//);
            my $closes = ($code =~ tr/}//);
            $opened = 1 if $opens > 0;
            $depth += $opens - $closes;
            if ($opened && $depth <= 0) {
                if (@comments != 3 || $comments[0] ne '// Arrange' || $comments[1] ne '// Act' || $comments[2] ne '// Assert') {
                    $fail->("$name must contain exactly the comments // Arrange, // Act, // Assert in that order");
                }
                $state = 0;
            }
        }
        return (\@findings);
    },
};
