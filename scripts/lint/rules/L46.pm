# L46 Change records (BB 10.6): every change record of docs/architecture/00-backbone.md has an id no other record has.
# A change record is a table row whose first cell is `CR-W<wave>-<n>`, in 10.6's table or in the table after the
# appendix's, where later records went. The land merges 00-backbone.md by union, and a branch's own merge of develop
# keeps both sides' new rows, so two branches that each took the next free id would both keep it and every citation of
# that id would name two records (CR-W13-173 on 2026-11-11). A document without the backbone (a fixture root of another
# rule) gives no finding.
package Lint::Rule::L46;

use strict;
use warnings;

# The backbone, relative to the checked root.
my $DOC = 'docs/architecture/00-backbone.md';

# A change record's first cell.
my $RECORD = qr/^\|\s*(CR-W[0-9]+-[0-9]+)\s*\|/a;

return {
    id => 'L46',
    finish => sub {
        my ($context) = @_;
        my $text = Lint::slurp("$context->{root}/$DOC");
        return [] unless defined $text;
        my (@findings, %first);
        my @lines = split /\n/, $text, -1;
        for my $index (0 .. $#lines) {
            next unless $lines[$index] =~ $RECORD;
            my ($id, $line) = ($1, $index + 1);
            if ($first{$id}) {
                push @findings, { key => $line, path => $DOC, text => Lint::finding('L46', $DOC, $line,
                    "change record $id repeats the id of the record on line $first{$id}; give one of them the next id that no "
                    . "record has, and renumber its citations (BB 10.6)") };
                next;
            }
            $first{$id} = $line;
        }
        return \@findings;
    },
};
