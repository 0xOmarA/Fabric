# Tagged allowlists of the boundary rules L24 to L27 (BB 1.7; docs/TESTING.md section 3): every entry's reason starts
# with a tag that says which kind of exception it is, `path[:symbol]  # tag: reason`, so a reviewer sees at a glance
# why a spawn, a kill, a window-server call or a test-only name is allowed, and a rule can count the entries of one
# kind (L25 allows at most one real kill per store kind). A tag is a lower-case word, optionally with one value
# (`store:inbox:`), followed by a colon and a blank or the end of the reason.
package Lint::Tags;

use strict;
use warnings;
use Lint::Lists;

# tag_of($reason): the tag a reason starts with as [word, value or undef], or undef when it starts with none.
sub tag_of {
    my ($reason) = @_;
    return undef unless defined $reason;
    return undef unless $reason =~ /^([a-z][a-z-]*)(?::([A-Za-z0-9_]+))?:(?:[\t ]|$)/;
    return [$1, $2];
}

# check($context, $rule, \%tags, $visit): the findings of scripts/allow/<rule>.txt about tags, each as a list-phase
# finding of the rule at the entry's line. %tags maps each allowed tag word to 1 (the tag takes no value) or to 2 (it
# takes one, as `store:<kind>:`). An entry with a reason but no allowed tag, or with a value where none belongs (or
# none where one does), is a finding. $visit, when given, is called with (entry, word, value, add) for every entry
# whose tag is allowed, so a rule can judge the values and count entries; `add->($entry, $message)` records a finding.
# Entries without a reason are left to the engine, which reports them already.
sub check {
    my ($context, $rule, $tags, $visit) = @_;
    my $file = "scripts/allow/$rule.txt";
    my $entries = Lint::Lists::entry_list($context->{root}, $file);
    my @findings;
    my $add = sub {
        my ($entry, $message) = @_;
        push @findings, { text => Lint::finding($rule, $entry->{file}, $entry->{line}, $message), phase => 2, key => $entry->{line} };
    };
    my $names = join(', ', map { $tags->{$_} == 2 ? "$_:<value>:" : "$_:" } sort keys %$tags);
    for my $entry (@$entries) {
        next unless defined $entry->{reason};
        my $tag = tag_of($entry->{reason});
        my ($word, $value) = $tag ? @$tag : (undef, undef);
        my $kind = defined $word ? $tags->{$word} : undef;
        if (!defined $kind || ($kind == 2) != defined $value) {
            $add->($entry, "allowlist entry $entry->{key} carries no tag of $rule; start its reason with one of $names (docs/TESTING.md section 3)");
            next;
        }
        $visit->($entry, $word, $value, $add) if $visit;
    }
    return @findings;
}

1;
