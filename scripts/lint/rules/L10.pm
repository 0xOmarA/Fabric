# L10 Crash and isolation escapes (BB 0.2): no @unchecked Sendable, nonisolated(unsafe), DispatchQueue.main.sync,
# fatalError or precondition in Sources, no @unchecked Sendable or nonisolated(unsafe) in Tests (the two opt-outs of
# the compiler's concurrency checking; a test may still stop on a broken literal with preconditionFailure), and
# `swift format lint --strict --parallel --debug-disable-pretty-print`
# with NeverForceUnwrap, NeverUseForceTry and NeverUseImplicitlyUnwrappedOptionals (parse failures count too). The
# pretty-printer is off because none of its findings belong to the rule: it is most of swift-format's time, and the
# files are checked on every core. `--debug-disable-pretty-print` is a hidden option of swift-format; a toolchain
# without it makes swift-format exit with a usage error, which is an internal error of the run, never a clean one.
package Lint::Rule::L10;

use strict;
use warnings;
use JSON::PP ();

my $ESCAPE = Lint::pattern('@unchecked[[:space:]]+Sendable|nonisolated\(unsafe\)|DispatchQueue\.main\.sync|(^|[^A-Za-z0-9_])fatalError\(|(^|[^A-Za-z0-9_])precondition(Failure)?\(');
# The opt-outs of concurrency checking, which Tests may not use either: test code is compiled in Swift 6 language mode
# too, and an unchecked type there hides the same data races.
my $UNCHECKED = Lint::pattern('@unchecked[[:space:]]+Sendable|nonisolated\(unsafe\)');
my @FORMAT_RULES = ('NeverForceUnwrap', 'NeverUseForceTry', 'NeverUseImplicitlyUnwrappedOptionals');

# location_order($a, $b): sort order of two swift-format lines, `path:line:column: message`, by path (bytes), line and
# column as numbers, then text; a line without a location sorts after every line with one.
sub location_order {
    my ($left, $right) = @_;
    my @a = $left =~ /\A(.*?):([0-9]+):([0-9]+):/s;
    my @b = $right =~ /\A(.*?):([0-9]+):([0-9]+):/s;
    return (@a ? 0 : 1) <=> (@b ? 0 : 1) || $left cmp $right if !@a || !@b;
    return $a[0] cmp $b[0] || $a[1] <=> $b[1] || $a[2] <=> $b[2] || $left cmp $right;
}

return {
    id => 'L10',
    bases => ['Sources', 'Tests'],
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^(?:Sources|Tests)/} },
    scan => sub {
        my ($file) = @_;
        if ($file->rel =~ m{^Tests/}) {
            return ([map { { text => Lint::finding('L10', $file->rel, $_, 'unchecked concurrency in test code (BB 0.2)') } }
                Lint::hits($file->nostr, $UNCHECKED)]);
        }
        return ([map { { text => Lint::finding('L10', $file->rel, $_, 'crash or isolation escape (BB 0.2)') } }
            Lint::hits($file->nostr, $ESCAPE)]);
    },
    tools => sub {
        my ($context) = @_;
        my $root = $context->{root};
        return () unless -d "$root/Sources";
        my @targets = ('--recursive', "$root/Sources");
        if ($context->{changed}) {
            @targets = map { "$root/$_->{rel}" } grep {
                $_->{kind} eq 'swift' && $_->{rel} =~ m{^Sources/} && $context->{changed}{ $_->{rel} }
            } @{ $context->{files} };
            return () unless @targets;
        }
        return {
            name => 'swift-format',
            run => sub {
                my ($tools) = @_;
                my $dump = $tools->run(['swift', 'format', 'dump-configuration']);
                return { stage => 'dump', result => $dump } unless $dump->{ok};
                my $configuration = eval { JSON::PP->new->decode(Lint::slurp($dump->{out}) // '') };
                return { stage => 'config' } unless ref $configuration eq 'HASH' && ref $configuration->{rules} eq 'HASH';
                my %rules = map { $_ => JSON::PP::false } keys %{ $configuration->{rules} };
                $rules{$_} = JSON::PP::true for @FORMAT_RULES;
                my $json = JSON::PP->new->canonical->encode({ version => 1, rules => \%rules });
                # swift-format exits 1 when it has diagnostics, which is the normal way to report findings.
                my $lint = $tools->run([
                    'swift', 'format', 'lint', '--strict', '--parallel', '--debug-disable-pretty-print',
                    '--configuration', $json, @targets,
                ], okmax => 1, merge => 1);
                return { stage => 'lint', result => $lint };
            },
        };
    },
    finish => sub {
        my ($context) = @_;
        my $job = $context->{jobs}{'swift-format'};
        return [] unless $job && $job->{result};
        my $run = $job->{result};
        if ($run->{stage} eq 'config') {
            $context->{error}->('swift format dump-configuration printed no configuration with rules');
            return [];
        }
        return [] unless $run->{stage} eq 'lint' && $run->{result}{ok};
        my $root = $context->{root};
        my @hits;
        # Only the three crash rules and parse failures count here. With the pretty-printer off swift-format prints
        # no layout finding (Indentation, LineLength, ...), and the filter still drops any other rule's line in case
        # a toolchain prints one.
        for my $hit (split /\n/, Lint::slurp($run->{result}{out}) // '') {
            next if $hit eq '';
            if ($hit !~ /\[(?:NeverForceUnwrap|NeverUseForceTry|NeverUseImplicitlyUnwrappedOptionals)\]/) {
                next if $hit =~ /\[[A-Za-z].*\]/s;
            }
            $hit = substr($hit, length("$root/")) if substr($hit, 0, length("$root/")) eq "$root/";
            push @hits, $hit;
        }
        # With --parallel the files finish in any order, so the lines are put in path, line and column order (a
        # line without a location, such as a tool message, after them in text order): the same tree always prints
        # the same output.
        my @findings;
        my $sequence = 0;
        for my $hit (sort { location_order($a, $b) } @hits) {
            push @findings, { phase => 1, key => $sequence++, text => "L10 $hit" };
        }
        return \@findings;
    },
};
