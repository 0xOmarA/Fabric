# L49 Unloggable secrets (BB 7.3, F14): every type of a shipped module that holds a key, a token or another secret
# fails to compile in a log line. The rule runs scripts/check-unloggable.sh over the symbol graphs of the debug build
# (the same graphs and build as L6: `--symbol-graphs`, or the incremental build of `--graph-build`) and that build's
# modules: the script takes the list of holders from the graphs, compiles a logging snippet for each one a snippet can
# name, and judges the others by their printable conformances. Each failure is a finding at the type's declaration.
#
# A root without Package.swift (lint's own fixtures) has graphs and no modules: the script then judges every holder
# by its conformances alone (`--graphs-only`); without `--symbol-graphs` such a root has nothing to check. With
# `--changed` the rule runs only when a Swift file under Sources differs from the base: a change elsewhere cannot add or
# alter a type, and the check costs a type-check of every holder.
package Lint::Rule::L49;

use strict;
use warnings;
use File::Basename ();
use File::Spec ();

# The script beside this repository's lint, whatever --root names.
my $SCRIPT = File::Spec->rel2abs(File::Basename::dirname(__FILE__) . '/../../check-unloggable.sh');

return {
    id => 'L49',
    tools => sub {
        my ($context) = @_;
        my $root = $context->{root};
        return () unless -d "$root/Sources";
        my $folder = $context->{symbol_graphs} // $context->{graph_build};
        # A root that is no package and was handed no graphs has nothing to check against.
        return () if !defined $context->{symbol_graphs} && !-f "$root/Package.swift";
        # --changed (every helper's lint): only when a Swift file of Sources differs from the base, since nothing else
        # can add, change or remove a type that holds a secret. The full lint and test.sh's run it always.
        if (my $changed = $context->{changed}) {
            return () unless grep { m{\ASources/.*\.swift\z} } keys %$changed;
        }
        return {
            name => 'unloggable',
            run => sub {
                my ($tools) = @_;
                return { stage => 'unset' } unless defined $folder;
                my @check = ('bash', $SCRIPT, '--symbol-graphs', $folder, '--sources-root', $root);
                if (-f "$root/Package.swift") {
                    my @swift = ('swift', 'build', '--package-path', $root, @{ $context->{build_args} });
                    if (!defined $context->{symbol_graphs}) {
                        # The build L6 runs too; SwiftPM serialises the two on the build folder's lock.
                        my $build = $tools->run([@swift], merge => 1);
                        return { stage => 'build', result => $build } unless $build->{ok};
                    }
                    my $bin = $tools->run([@swift, '--show-bin-path']);
                    return { stage => 'bin' } unless $bin->{ok};
                    my $path = Lint::slurp($bin->{out}) // '';
                    $path =~ s/\s+\z//;
                    push @check, '--modules-dir', $path;
                } else {
                    push @check, '--graphs-only';
                }
                return { stage => 'folder', folder => $folder } unless -d $folder;
                my $result = $tools->run(\@check, okmax => 1);
                return { stage => 'check', status => $result->{status}, report => Lint::slurp($result->{err}) // '' };
            },
        };
    },
    finish => sub {
        my ($context) = @_;
        my $job = $context->{jobs}{unloggable};
        return [] unless $job && $job->{result};
        my $run = $job->{result};
        my $root = $context->{root};
        if ($run->{stage} eq 'unset') {
            $context->{error}->('L49 needs the symbol graphs of a debug build: --symbol-graphs or --graph-build');
            return [];
        }
        if ($run->{stage} eq 'build') {
            my @tail = split /\n/, Lint::slurp($run->{result}{out}) // '';
            my $text = join('', map { "$_\n" } @tail[($#tail >= 2 ? $#tail - 2 : 0) .. $#tail]);
            return [{ text => Lint::finding('L49', 'Package.swift', 1,
                'swift build of the modules failed: ' . Lint::characters($text, 400)) }];
        }
        if ($run->{stage} eq 'bin') {
            $context->{error}->('swift build --show-bin-path failed, so the modules to check against are unknown');
            return [];
        }
        if ($run->{stage} eq 'folder') {
            $context->{error}->("the symbol graph folder $run->{folder} does not exist; build with scripts/lib/swift-flags.sh first");
            return [];
        }
        return [] unless $run->{stage} eq 'check' && $run->{status} == 1;
        my @findings;
        my $sequence = 0;
        for my $line (split /\n/, $run->{report}) {
            next unless $line =~ s/\Acheck-unloggable: //;
            next if $line =~ / is unloggable/ || $line =~ /logs only its class name/ || $line =~ / types hold a secret \(/
                || $line =~ /does not compile in a \.public interpolation/;
            my ($file, $number) = ('scripts/check-unloggable.sh', 1);
            if ($line =~ /\(([^()\s:]+\.swift):([0-9]+)\)/) {
                ($file, $number) = ("Sources/$1", $2);
            }
            push @findings, { key => $sequence++, text => Lint::finding('L49', $file, $number,
                Lint::characters("$line (BB 7.3: a type holding a secret must not compile in a log line)", 400)) };
        }
        push @findings, { key => $sequence++, text => Lint::finding('L49', 'scripts/check-unloggable.sh', 1,
            'check-unloggable.sh failed without naming a type') } unless @findings;
        return \@findings;
    },
};
