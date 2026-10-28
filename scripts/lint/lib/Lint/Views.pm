# Views of one source file that the lint rules match their patterns against (BB 1.7). Each view keeps the file's line
# numbers, so a hit on line n of a view is a finding on line n of the file. The views were ported from the awk and
# sed programs of the former scripts/lint.sh, with the same state machines and the same quirks, because the engine's
# findings must equal the old script's byte for byte (scripts/lint/parity.sh). Files are handled as bytes: every
# character these machines react to is ASCII, and a UTF-8 sequence never contains an ASCII byte.
package Lint::Views;

use strict;
use warnings;

# code_lines(\@lines): the lines without comments, string literals kept. A block comment's state carries over to
# the next line; a string literal ends with its line. Ported from code_of (`//` ends the line, `/*` opens a block
# comment that the first `*/` closes, a backslash in a string keeps the next character).
sub code_lines {
    my ($lines) = @_;
    my @out;
    my $inblock = 0;
    for my $line (@$lines) {
        my $out = '';
        my $i = 0;
        my $n = length $line;
        my $instr = 0;
        while ($i < $n) {
            if ($inblock) {
                my $close = index($line, '*/', $i);
                if ($close < 0) { $i = $n; last }
                $inblock = 0;
                $i = $close + 2;
                next;
            }
            pos($line) = $i;
            if ($instr) {
                $line =~ m{\G((?:[^"\\]+|\\.?)*)("?)}gs;
                $out .= $1;
                if ($2 eq '"') { $out .= '"'; $instr = 0 }
                $i = pos($line);
                next;
            }
            if ($line =~ m{\G(.*?)(/\*|//|")}gs) {
                $out .= $1;
                if ($2 eq '/*') { $inblock = 1; $i = pos($line); next }
                if ($2 eq '//') { $i = $n; last }
                $out .= '"';
                $instr = 1;
                $i = pos($line);
                next;
            }
            $out .= substr($line, $i);
            $i = $n;
        }
        push @out, $out;
    }
    return \@out;
}

# nostr_lines(\@code): code_lines with the contents of every string literal blanked (`"..."` becomes `""`), so words
# inside strings never match. Ported from the sed of nostr_of.
sub nostr_lines {
    my ($code) = @_;
    my @out = @$code;
    s/"(?:[^"\\]|\\.)*"/""/gs for @out;
    return \@out;
}

# stripped_lines(\@lines): the view of rule L9: every line without the contents of its string literals, including
# multi-line ones whose state carries over to the next line; a trailing `//` comment is kept verbatim. Ported from
# the awk function stripped of the former rule L9.
sub stripped_lines {
    my ($lines) = @_;
    my @out;
    my $inmulti = 0;
    for my $line (@$lines) {
        my $out = '';
        my $i = 0;
        my $n = length $line;
        LINE: while ($i < $n) {
            pos($line) = $i;
            if ($inmulti) {
                $line =~ m{\G(?:\\.?|(?!""")[^\\])*}gs;
                $i = pos($line);
                if ($i < $n) { $inmulti = 0; $i += 3 }
                next;
            }
            if ($line =~ m{\G(.*?)("""|//|")}gs) {
                $out .= $1;
                my $mark = $2;
                $i = pos($line);
                if ($mark eq '"""') { $inmulti = 1; next }
                if ($mark eq '//') { $out .= substr($line, $i - 2); last LINE }
                $line =~ m{\G(?:[^"\\]|\\.?)*}gs;
                $i = pos($line) + 1;
                next;
            }
            $out .= substr($line, $i);
            $i = $n;
        }
        push @out, $out;
    }
    return \@out;
}

# split_lines(\@lines): the three views of rule L16, as { code, strings, full }: code without comments and with
# the contents of string literals blanked, only the contents of string literals, and code without comments with
# strings kept. Unlike code_lines it follows nested block comments, multi-line (`"""`), raw (`#"..."#`) and
# interpolated strings; an interpolation reads as one `~` in the strings view. Ported from l16_split.
sub split_lines {
    my ($lines) = @_;
    my (@code, @strings, @full);
    my $depth = 0;
    my $sp = 0;
    my (@kind, @hashes, @parens);
    for my $line (@$lines) {
        my $n = length $line;
        my $i = 0;
        my ($code, $strs, $kept) = ('', '', '');
        while ($i < $n) {
            if ($depth > 0) {
                pos($line) = $i;
                if ($line =~ m{\G.*?(/\*|\*/)}gs) {
                    $depth += $1 eq '/*' ? 1 : -1;
                    $i = pos($line);
                } else {
                    $i = $n;
                }
                next;
            }
            my $c = substr($line, $i, 1);
            my $top = $sp > 0 ? $kind[$sp] : '';
            if ($top eq 's' || $top eq 'm') {
                my $h = '#' x $hashes[$sp];
                my $hl = length $h;
                if ($top eq 'm' && substr($line, $i, 3 + $hl) eq "\"\"\"$h") {
                    $sp--;
                    $code .= "\"\"\"$h";
                    $kept .= "\"\"\"$h";
                    $i += 3 + $hl;
                    next;
                }
                if ($top eq 's' && substr($line, $i, 1 + $hl) eq "\"$h") {
                    $sp--;
                    $code .= "\"$h";
                    $kept .= "\"$h";
                    $i += 1 + $hl;
                    next;
                }
                if ($c eq '\\' && substr($line, $i + 1, $hl) eq $h) {
                    my $e = substr($line, $i + 1 + $hl, 1);
                    if ($e eq '(') {
                        $sp++;
                        $kind[$sp] = 'i';
                        $parens[$sp] = 1;
                        $code .= "\\$h(";
                        $kept .= "\\$h(";
                        $strs .= '~';
                        $i += 2 + $hl;
                        next;
                    }
                    $strs .= $c . $e;
                    $code .= '  ';
                    $kept .= $c . $h . $e;
                    $i += 2 + $hl;
                    next;
                }
                pos($line) = $i;
                if ($line =~ m{\G([^"\\]+)}gs) {
                    my $run = $1;
                    $strs .= $run;
                    $code .= ' ' x length $run;
                    $kept .= $run;
                    $i = pos($line);
                    next;
                }
                $strs .= $c;
                $code .= ' ';
                $kept .= $c;
                $i++;
                next;
            }
            if ($c eq '/') {
                my $d = substr($line, $i, 2);
                last if $d eq '//';
                if ($d eq '/*') { $depth = 1; $i += 2; next }
            }
            if ($c eq '#' || $c eq '"') {
                my $j = $i;
                $j++ while substr($line, $j, 1) eq '#';
                if (substr($line, $j, 1) eq '"') {
                    my $count = $j - $i;
                    $sp++;
                    $hashes[$sp] = $count;
                    my $q;
                    if (substr($line, $j, 3) eq '"""') { $kind[$sp] = 'm'; $q = '"""' } else { $kind[$sp] = 's'; $q = '"' }
                    my $open = ('#' x $count) . $q;
                    $code .= $open;
                    $kept .= $open;
                    $strs .= ' ';
                    $i = $j + length $q;
                    next;
                }
            }
            if ($top eq 'i') {
                if ($c eq '(') {
                    $parens[$sp]++;
                } elsif ($c eq ')' && --$parens[$sp] == 0) {
                    $sp--;
                    $code .= $c;
                    $kept .= $c;
                    $i++;
                    next;
                }
            }
            pos($line) = $i + 1;
            if ($line =~ m{\G([^/#"()]*)}gs) {
                my $run = $c . $1;
                $code .= $run;
                $kept .= $run;
                $i = pos($line);
                next;
            }
            $code .= $c;
            $kept .= $c;
            $i++;
        }
        $sp-- while $sp > 0 && $kind[$sp] ne 'm';
        push @code, $code;
        push @strings, $strs;
        push @full, $kept;
    }
    return { code => \@code, strings => \@strings, full => \@full };
}

# python_lines(\@lines): a Python file with every comment line emptied (the view of rule L16 for Python).
sub python_lines {
    my ($lines) = @_;
    my @out = @$lines;
    s/^[\t\n\x0b\f\r ]*#.*$//s for @out;
    return \@out;
}

1;
