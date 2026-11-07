# L37 Engine seam (BB 1.7; agent access 6.0, 20.1 as AA-L7; CR-W12-110): tools and event kinds reach the engine only
# through `AccountReads`, `DirectoryReads`, `DeviceReads` and `CommandDrafts`, so the seam's grant filter is the only
# way a tool sees a room. Sources/FabricAgentAccess/Tools/ and Events/Kinds/ name no `DatabaseReader` and no store row
# type (a type whose name ends in `Row`), hold no SQL string (a string literal that starts with an upper-case SELECT, INSERT,
# UPDATE, DELETE, CREATE, REPLACE or WITH followed by a space) and construct no `VisibleRoom`.
package Lint::Rule::L37;

use strict;
use warnings;

my $READER = qr/(?<![A-Za-z0-9_])(DatabaseReader|[A-Z][A-Za-z0-9_]*Row)(?![A-Za-z0-9_])/a;
my $VISIBLE = qr/(?<![A-Za-z0-9_.])VisibleRoom\s*(?:\.\s*init\s*)?\(/a;
my $SQL = qr/"\s*(?:SELECT|INSERT|UPDATE|DELETE|CREATE|REPLACE|WITH)\s/a;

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
        my $add = sub { push @findings, { text => Lint::finding('L37', $rel, $_[0], "$_[1]; reach the engine through AccountReads, DirectoryReads, DeviceReads or CommandDrafts (agent access 6.0, AA-L7)") } };
        for my $index (0 .. $#$code) {
            while ($code->[$index] =~ /$READER/g) {
                $add->($index + 1, "$1 is the store's, below the seam");
            }
            $add->($index + 1, 'VisibleRoom is constructed only by the seam') if $code->[$index] =~ $VISIBLE;
            $add->($index + 1, 'an SQL string reads the store below the seam') if $full->[$index] =~ $SQL;
        }
        return (\@findings);
    },
};
