# L31 Reference leak (DESIGN.md 1.3 principle 19, 4.4 and 5.5; W14.17): the reference captures the design is judged
# against (Slack's public captures, the owner's captures, the approved renders) live outside git in
# `.build/design-refs/`, and no tracked file may carry one into the repository. A tracked file is a finding when
#
# - its path lies under `.build/design-refs/` (a forced add of an ignored file);
# - its content is byte for byte a file of the references (the same git blob hash, so a renamed or moved copy is
#   caught), wherever it lies; or
# - its file name is the `file` of an entry of any `index.json` under the references (the captures' own names).
#
# The references are the folder FABRIC_DESIGN_REFS names (lint's own tests), else `.build/design-refs/` of the checked
# root, else that of the main working tree of the root's repository (a worktree's own `.build` holds none). A Mac
# without the folder has no captures to leak, and only the path rule applies. Tracked files come from one
# `git ls-files -s`, the references' hashes from one `git hash-object --stdin-paths`, so the rule starts the same three
# tools whatever the number of files.
package Lint::Rule::L31;

use strict;
use warnings;
use JSON::PP ();
use File::Find ();

# The references folder, relative to a repository root.
my $REFERENCES = '.build/design-refs';

# references_folder($tools, $root): the references folder this run reads, or undef when there is none.
sub references_folder {
    my ($tools, $root) = @_;
    if (defined $ENV{FABRIC_DESIGN_REFS} && $ENV{FABRIC_DESIGN_REFS} ne '') {
        return -d $ENV{FABRIC_DESIGN_REFS} ? $ENV{FABRIC_DESIGN_REFS} : undef;
    }
    return "$root/$REFERENCES" if -d "$root/$REFERENCES";
    my $common = $tools->run(['git', '-C', $root, 'rev-parse', '--path-format=absolute', '--git-common-dir']);
    return undef unless $common->{ok};
    my $git = Lint::slurp($common->{out}) // '';
    chomp $git;
    return undef unless $git =~ m{\A(.+)/\.git\z};
    return -d "$1/$REFERENCES" ? "$1/$REFERENCES" : undef;
}

return {
    id => 'L31',
    whole_tree => 1,
    tools => sub {
        my ($context) = @_;
        my $root = $context->{root};
        return {
            name => 'references',
            run => sub {
                my ($tools) = @_;
                my $listed = $tools->run(['git', '-C', $root, 'ls-files', '-z', '-s']);
                return { stage => 'ls-files' } unless $listed->{ok};
                my @tracked;
                for my $record (grep { $_ ne '' } split /\0/, (Lint::slurp($listed->{out}) // '')) {
                    next unless $record =~ /\A[0-7]+ ([0-9a-f]+) [0-9]+\t(.+)\z/s;
                    push @tracked, { hash => $1, path => $2 };
                }
                my $folder = references_folder($tools, $root);
                return { stage => 'done', tracked => \@tracked, hashes => {}, names => {} } unless defined $folder;
                my (@files, %names);
                File::Find::find({ no_chdir => 1, wanted => sub { push @files, $File::Find::name if -f $File::Find::name } }, $folder);
                @files = sort @files;
                for my $index (grep { m{(?:\A|/)index\.json\z} } @files) {
                    my $entries = eval { JSON::PP->new->decode(Lint::slurp($index) // '') };
                    next unless ref $entries eq 'ARRAY';
                    for my $entry (grep { ref $_ eq 'HASH' && defined $_->{file} && !ref $_->{file} } @$entries) {
                        (my $name = $entry->{file}) =~ s{.*/}{};
                        $names{$name} = 1 if $name ne '';
                    }
                }
                my %hashes;
                if (@files) {
                    my $list = "$tools->{work}/L31.references.txt";
                    open(my $fh, '>', $list) or return { stage => 'list' };
                    print $fh "$_\n" for @files;
                    close $fh;
                    my $hashed = $tools->run(['git', 'hash-object', '--no-filters', '--stdin-paths'], stdin => $list);
                    return { stage => 'hash-object' } unless $hashed->{ok};
                    my @values = split /\n/, (Lint::slurp($hashed->{out}) // '');
                    return { stage => 'hash-count' } unless @values == @files;
                    $hashes{ $values[$_] } = 1 for 0 .. $#values;
                }
                return { stage => 'done', tracked => \@tracked, hashes => \%hashes, names => \%names };
            },
        };
    },
    finish => sub {
        my ($context) = @_;
        my $ran = $context->{jobs}{references};
        return [] unless $ran && $ran->{result};
        my $job = $ran->{result};
        if ($job->{stage} ne 'done') {
            $context->{error}->("L31 could not read the tracked files or the references ($job->{stage})");
            return [];
        }
        my @findings;
        for my $file (sort { $a->{path} cmp $b->{path} } @{ $job->{tracked} }) {
            my $path = $file->{path};
            (my $name = $path) =~ s{.*/}{};
            my $why;
            if (index($path, "$REFERENCES/") == 0) {
                $why = "a tracked file under $REFERENCES/; reference captures stay outside git (DESIGN.md principle 19)";
            } elsif ($job->{hashes}{ $file->{hash} }) {
                $why = "a copy of a reference capture in $REFERENCES/; never track one (DESIGN.md principle 19)";
            } elsif ($job->{names}{$name}) {
                $why = "carries the file name of a reference capture listed in a $REFERENCES index.json (DESIGN.md principle 19)";
            }
            push @findings, { text => Lint::finding('L31', $path, 1, $why) } if defined $why;
        }
        return \@findings;
    },
};
