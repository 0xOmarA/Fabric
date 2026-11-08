# L37 Engine seam (BB 1.7; agent access 6.0, 20.1 as AA-L7; CR-W12-110): tools and event kinds reach the engine only
# through `AccountReads`, `DirectoryReads`, `DeviceReads` and `CommandDrafts`, so the seam's grant filter is the only
# way a tool sees a room. Sources/FabricAgentAccess/Tools/ and Events/Kinds/ name no `DatabaseReader` and no store row
# type (a type whose name ends in `Row`), hold no SQL string (a string literal that starts with an upper-case SELECT, INSERT,
# UPDATE, DELETE, CREATE, REPLACE or WITH followed by a space, a one-line literal or a multi-line `"""` one whose first
# content line does, the way the store writes most of its SQL) and construct no `VisibleRoom`.
package Lint::Rule::L37;

use strict;
use warnings;

my $READER = qr/(?<![A-Za-z0-9_])(DatabaseReader|[A-Z][A-Za-z0-9_]*Row)(?![A-Za-z0-9_])/a;
my $VISIBLE = qr/(?<![A-Za-z0-9_.])VisibleRoom\s*(?:\.\s*init\s*)?\(/a;
my $KEYWORD = qr/(?:SELECT|INSERT|UPDATE|DELETE|CREATE|REPLACE|WITH)\s/a;
my $SQL = qr/"\s*$KEYWORD/a;
my $MULTILINE = qr/#*"""#*/a;
my $STARTS_SQL = qr/^\s*$KEYWORD/a;

# The 0-based indexes of the lines that open a multi-line (`"""`) literal whose first non-blank content line starts
# with an SQL keyword. The code view keeps every literal's delimiters and blanks its contents, so each `"""` token there
# opens or closes one literal in turn (Lint::SwiftText::code, which follows multi-line literals; the line view of
# $file->code does not); the content is read from the full view.
sub multiline_sql {
    my ($code, $full) = @_;
    my ($inside, @lines) = (0);
    for my $index (0 .. $#$code) {
        my $tokens = () = $code->[$index] =~ /$MULTILINE/g;
        for (1 .. $tokens) {
            $inside = !$inside;
            next unless $inside;
            my $next = $index + 1;
            $next++ while $next <= $#$full && $full->[$next] =~ /^\s*$/;
            push @lines, $index if $next <= $#$full && $full->[$next] =~ $STARTS_SQL;
        }
    }
    return @lines;
}

return {
    id => 'L37',
    bases => ['Sources/FabricAgentAccess/Tools'],
    wants => sub {
        my ($rel, $kind) = @_;
        return $kind eq 'swift' && $rel =~ m{^Sources/FabricAgentAccess/(?:Tools|Events/Kinds)/};
    },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $code = $file->code;
        my $full = Lint::SwiftText::full($file);
        my @findings;
        my $add = sub { push @findings, { line => $_[0], text => Lint::finding('L37', $rel, $_[0], "$_[1]; reach the engine through AccountReads, DirectoryReads, DeviceReads or CommandDrafts (agent access 6.0, AA-L7)") } };
        for my $index (0 .. $#$code) {
            while ($code->[$index] =~ /$READER/g) {
                $add->($index + 1, "$1 is the store's, below the seam");
            }
            $add->($index + 1, 'VisibleRoom is constructed only by the seam') if $code->[$index] =~ $VISIBLE;
            $add->($index + 1, 'an SQL string reads the store below the seam') if $full->[$index] =~ $SQL;
        }
        $add->($_ + 1, 'an SQL string reads the store below the seam') for multiline_sql(Lint::SwiftText::code($file), $full);
        @findings = sort { $a->{line} <=> $b->{line} } @findings;
        return ([map { { text => $_->{text} } } @findings]);
    },
};
