# L6 Doc comments (BB 1.7): every symbol whose location is in the module's own sources has a doc comment
# (compiler-synthesised memberwise initialisers excluded). The symbols come from the graphs the compiler writes
# during the debug build (`-emit-symbol-graph`, swift settings of Package.swift that write into the package's
# `.build/symbolgraphs`, the folder fabric_symbol_graph_folder of scripts/lib/swift-flags.sh names): scripts/test.sh
# builds and then runs `lint.sh --rules L6 --symbol-graphs <root>/.build/symbolgraphs`; a lint run without
# --symbol-graphs runs that incremental build itself first, with the shared options of swift-flags.sh
# (--graph-build). Nothing is extracted after the build. With --changed the rule runs only when a Swift file under Sources
# differs from the base.
#
# Guards (internal errors, never a clean run): a Sources target without `<T>.symbols.json` in the folder, and a
# target whose graphs hold symbols but none located in its own sources folder. The second catches a silent change in
# the location format, which would otherwise make every symbol look foreign or unplaced: it counts every symbol, not
# only those with a `location`, so graphs that lost or renamed that key fail it too.
package Lint::Rule::L6;

use strict;
use warnings;
use File::Glob ();

# The most jq processes the rule runs at once; each reads the graphs of every K-th target.
my $SHARDS = 8;

# jq program over the graphs of some targets. For each graph it prints a header `#<TAB><graph file><TAB><symbols in
# the target's own folder><TAB><all its symbols, with a location or without>`, then the symbols of Sources without a
# doc comment as `file<TAB>line<TAB>path<TAB>kind`. An init at the location of its own type is the synthesised memberwise one.
my $JQ = 'def key($path; $uri; $pos): ($path | join(".")) + "|" + $uri + "|" + ($pos.line | tostring) + ":" + ($pos.character | tostring);
(input_filename | split("/") | last) as $graph
| ($prefix + ($graph | rtrimstr(".symbols.json") | split("@") | first) + "/") as $own
| .symbols as $all
| "#\t\($graph)\t\([$all[] | select(.location != null and (.location.uri | startswith($own)))] | length)\t\($all | length)",
  ( ($all | map(select(.location != null) | {key: key(.pathComponents; .location.uri; .location.position), value: true}) | from_entries) as $at
  | $all[]
  | select(.location != null and (.location.uri | startswith($prefix)) and .docComment == null)
  | select((.kind.identifier == "swift.init" and ($at[key(.pathComponents[:-1]; .location.uri; .location.position)] // false)) | not)
  | "\(.location.uri | ltrimstr("file://"))\t\(.location.position.line + 1)\t\(.pathComponents | join("."))\t\(.kind.identifier)" )';

# targets(\@files): the Sources targets, the visible folders directly in Sources that hold Swift files, in byte order.
sub targets {
    my ($files) = @_;
    my %targets;
    for my $file (@$files) {
        $targets{$1} = 1 if $file->{kind} eq 'swift' && $file->{rel} =~ m{^Sources/([^/.][^/]*)/};
    }
    return sort keys %targets;
}

# graphs_of($folder, $target): the target's own graph and its extension graphs (`<T>@<Other>.symbols.json`).
sub graphs_of {
    my ($folder, $target) = @_;
    my @graphs = ("$folder/$target.symbols.json");
    push @graphs, sort(File::Glob::bsd_glob(quotemeta("$folder/$target") . '@*.symbols.json'));
    return @graphs;
}

# The compiler writes `<T>@<Other>.symbols.json` while T extends a type of Other and never deletes it: once the last
# such extension is gone the file stays behind with symbols that no longer exist. The main graph of a target is
# always current (written whenever its content changes), so only a hit of an extension graph is checked against the
# source: it is kept when its file still exists and the line still holds the symbol's name, or for an extension block,
# whose name is the extended type's own (`Array` for `extension [Int]`, the aliased type for a typealias), the word
# `extension`. A current graph always passes, since the compiler places a symbol at its name.
my %source_lines;
sub declared_at {
    my ($file, $line, $path, $kind) = @_;
    my ($name) = $path =~ /([^.]+(?:\(.*\))?)\z/;
    return 1 unless defined $name && defined $line && $line =~ /\A[0-9]+\z/;
    $name =~ s/\(.*\z//s;
    $name = 'extension' if defined $kind && $kind eq 'swift.extension';
    return 1 if $name eq '';
    if (!exists $source_lines{$file}) {
        (my $local = $file) =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge;
        my $text = Lint::slurp($local);
        $source_lines{$file} = defined $text ? [split /\n/, $text, -1] : undef;
    }
    my $lines = $source_lines{$file} or return 0;
    return 0 if $line < 1 || $line > @$lines;
    return index($lines->[$line - 1], $name) >= 0 ? 1 : 0;
}

return {
    id => 'L6',
    tools => sub {
        my ($context) = @_;
        my $root = $context->{root};
        return () unless -d "$root/Sources";
        my @targets = targets($context->{files});
        return () unless @targets;
        # --changed (every helper's lint): only when a Swift file of Sources differs from the base. A doc comment lives
        # in a Sources file and a graph is written from the Sources files, so a change elsewhere (tests, scripts,
        # documents) cannot add an undocumented symbol; the full lint and scripts/test.sh's run it always. Without this
        # a test-only change built the whole package for the graphs (L49 skips the same way).
        if (my $changed = $context->{changed}) {
            return () unless grep { m{\ASources/.*\.swift\z} } keys %$changed;
        }
        my $folder = $context->{symbol_graphs} // $context->{graph_build};
        return {
            name => 'symbol-graphs',
            run => sub {
                my ($tools) = @_;
                return { stage => 'unset' } unless defined $folder;
                if (!defined $context->{symbol_graphs}) {
                    my $build = $tools->run([
                        'swift', 'build', '--package-path', $root, @{ $context->{build_args} },
                    ], merge => 1);
                    return { stage => 'build', result => $build } unless $build->{ok};
                }
                return { stage => 'folder', folder => $folder } unless -d $folder;
                my @missing = grep { !-f "$folder/$_.symbols.json" } @targets;
                return { stage => 'missing', folder => $folder, missing => \@missing } if @missing;
                my $count = @targets < $SHARDS ? scalar @targets : $SHARDS;
                my @calls;
                for my $shard (0 .. $count - 1) {
                    my @graphs;
                    for (my $index = $shard; $index < @targets; $index += $count) {
                        push @graphs, graphs_of($folder, $targets[$index]);
                    }
                    push @calls, ['jq', '-r', '--arg', 'prefix', "file://$root/Sources/", $JQ, @graphs];
                }
                my @results = $tools->run_parallel(\@calls);
                return { stage => 'jq' } if grep { !$_->{ok} } @results;
                return { stage => 'symbols', outputs => [map { Lint::slurp($_->{out}) // '' } @results] };
            },
        };
    },
    finish => sub {
        my ($context) = @_;
        my $job = $context->{jobs}{'symbol-graphs'};
        return [] unless $job && $job->{result};
        my $run = $job->{result};
        my $root = $context->{root};
        if ($run->{stage} eq 'unset') {
            $context->{error}->('L6 needs the symbol graphs of a debug build: --symbol-graphs or --graph-build');
            return [];
        }
        if ($run->{stage} eq 'build') {
            my @tail = split /\n/, Lint::slurp($run->{result}{out}) // '';
            my $text = join('', map { "$_\n" } @tail[($#tail >= 2 ? $#tail - 2 : 0) .. $#tail]);
            return [{ text => Lint::finding('L6', 'Package.swift', 1,
                'swift build of the symbol graphs failed: ' . Lint::characters($text, 400)) }];
        }
        if ($run->{stage} eq 'folder') {
            $context->{error}->("the symbol graph folder $run->{folder} does not exist; build with scripts/lib/swift-flags.sh first");
            return [];
        }
        if ($run->{stage} eq 'missing') {
            $context->{error}->("Sources/$_ has no symbol graph $_.symbols.json in $run->{folder}") for @{ $run->{missing} };
            return [];
        }
        return [] unless $run->{stage} eq 'symbols';
        # Each graph's header and hits, in graph file order, so the output never depends on how the targets were
        # shared out among the jq calls.
        my (%hits, %own, %held);
        for my $output (@{ $run->{outputs} }) {
            my $graph;
            for my $line (split /\n/, $output) {
                if ($line =~ /\A#\t([^\t]*)\t([0-9]+)\t([0-9]+)\z/) {
                    my ($count, $all) = ($2, $3);
                    $graph = $1;
                    my ($target) = $graph =~ /\A([^@]*?)(?:@.*)?\.symbols\.json\z/;
                    next unless defined $target;
                    $own{$target} += $count;
                    $held{$target} += $all;
                    $hits{$graph} //= [];
                    next;
                }
                push @{ $hits{$graph} }, $line if defined $graph && $line ne '';
            }
        }
        # A target whose sources declare nothing (the dispatching executable's top-level code) has an empty graph;
        # one whose graphs hold symbols, none of them located in its own folder, is read wrong.
        for my $target (targets($context->{files})) {
            next if $own{$target} || !$held{$target};
            $context->{error}->("the symbol graphs of $target hold no symbol in Sources/$target/; the location format may have changed");
        }
        my @findings;
        my $sequence = 0;
        for my $graph (sort keys %hits) {
            for my $hit (@{ $hits{$graph} }) {
                my ($file, $line, $text, $kind) = split /\t/, $hit, 4;
                next if !defined $file || $file eq '';
                next if $graph =~ /@/ && !declared_at($file, $line, $text, $kind);
                $file = substr($file, length("$root/")) if substr($file, 0, length("$root/")) eq "$root/";
                push @findings, { key => $sequence++, text => Lint::finding('L6', $file, $line // '', "$text has no doc comment") };
            }
        }
        return \@findings;
    },
};
