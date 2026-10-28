# L6 Doc comments (BB 1.7): every symbol whose location is in the module's own sources has a doc comment
# (compiler-synthesised memberwise initialisers excluded), read from `swift package dump-symbol-graph`.
package Lint::Rule::L6;

use strict;
use warnings;

# jq program: symbols of the module's own sources without a doc comment, as `file<TAB>line<TAB>path`. An init at
# the location of its own type is the synthesised memberwise one.
my $JQ = 'def key($path; $uri; $pos): ($path | join(".")) + "|" + $uri + "|" + ($pos.line | tostring) + ":" + ($pos.character | tostring);
.symbols as $all
| ($all | map(select(.location != null) | {key: key(.pathComponents; .location.uri; .location.position), value: true}) | from_entries) as $at
| $all[]
| select(.location != null and (.location.uri | startswith($prefix)) and .docComment == null)
| select((.kind.identifier == "swift.init" and ($at[key(.pathComponents[:-1]; .location.uri; .location.position)] // false)) | not)
| "\(.location.uri | ltrimstr("file://"))\t\(.location.position.line + 1)\t\(.pathComponents | join("."))"';

return {
    id => 'L6',
    tools => sub {
        my ($context) = @_;
        my $root = $context->{root};
        return () unless -d "$root/Sources";
        my @scratch = defined $context->{scratch_path} ? ('--scratch-path', $context->{scratch_path}) : ();
        return {
            name => 'symbol-graph',
            run => sub {
                my ($tools) = @_;
                my $dump = $tools->run([
                    'swift', 'package', '--package-path', $root, '--cache-path', $context->{cache_path}, @scratch,
                    'dump-symbol-graph', '--minimum-access-level', 'private', '--skip-synthesized-members',
                ], merge => 1);
                return { stage => 'dump', result => $dump } unless $dump->{ok};
                my $written;
                for my $line (split /\n/, Lint::slurp($dump->{out}) // '') {
                    $written = $1 if $line =~ /^Files written to (.*)$/s;
                }
                return { stage => 'written' } unless defined $written && -d $written;
                my @graphs = sort(File::Glob::bsd_glob(quotemeta($written) . "/*.symbols.json"));
                return { stage => 'symbols', hits => '' } unless @graphs;
                my $jq = $tools->run(['jq', '-r', '--arg', 'prefix', "file://$root/Sources/", $JQ, @graphs]);
                return { stage => 'jq' } unless $jq->{ok};
                return { stage => 'symbols', hits => Lint::slurp($jq->{out}) // '' };
            },
        };
    },
    finish => sub {
        my ($context) = @_;
        my $job = $context->{jobs}{'symbol-graph'};
        return [] unless $job && $job->{result};
        my $run = $job->{result};
        my $root = $context->{root};
        if ($run->{stage} eq 'dump') {
            my @tail = split /\n/, Lint::slurp($run->{result}{out}) // '';
            my $text = join('', map { "$_\n" } @tail[($#tail >= 2 ? $#tail - 2 : 0) .. $#tail]);
            return [{ text => Lint::finding('L6', 'Package.swift', 1,
                'swift package dump-symbol-graph failed: ' . Lint::characters($text, 400)) }];
        }
        return [{ text => Lint::finding('L6', 'Package.swift', 1, 'dump-symbol-graph wrote no symbol graph') }]
            if $run->{stage} eq 'written';
        return [] unless $run->{stage} eq 'symbols';
        my @findings;
        my $sequence = 0;
        for my $hit (split /\n/, $run->{hits}) {
            my ($file, $line, $text) = split /\t/, $hit, 3;
            next if !defined $file || $file eq '';
            $file = substr($file, length("$root/")) if substr($file, 0, length("$root/")) eq "$root/";
            push @findings, { key => $sequence++, text => Lint::finding('L6', $file, $line // '', "$text has no doc comment") };
        }
        return \@findings;
    },
};
