# L10 Crash and isolation escapes (BB 0.2): no @unchecked Sendable, nonisolated(unsafe), DispatchQueue.main.sync,
# fatalError or precondition in Sources, and `swift format lint --strict` with NeverForceUnwrap, NeverUseForceTry
# and NeverUseImplicitlyUnwrappedOptionals (parse failures count too).
package Lint::Rule::L10;

use strict;
use warnings;
use JSON::PP ();

my $ESCAPE = Lint::pattern('@unchecked[[:space:]]+Sendable|nonisolated\(unsafe\)|DispatchQueue\.main\.sync|(^|[^A-Za-z0-9_])fatalError\(|(^|[^A-Za-z0-9_])precondition(Failure)?\(');
my @FORMAT_RULES = ('NeverForceUnwrap', 'NeverUseForceTry', 'NeverUseImplicitlyUnwrappedOptionals');

return {
    id => 'L10',
    bases => ['Sources'],
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Sources/} },
    scan => sub {
        my ($file) = @_;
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
                my $lint = $tools->run(['swift', 'format', 'lint', '--strict', '--configuration', $json, @targets], okmax => 1, merge => 1);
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
        my @findings;
        my $sequence = 0;
        # The pretty-printer rules (Indentation, LineLength, ...) cannot be switched off in a configuration; only
        # the three crash rules and parse failures count here.
        for my $hit (split /\n/, Lint::slurp($run->{result}{out}) // '') {
            next if $hit eq '';
            if ($hit !~ /\[(?:NeverForceUnwrap|NeverUseForceTry|NeverUseImplicitlyUnwrappedOptionals)\]/) {
                next if $hit =~ /\[[A-Za-z].*\]/s;
            }
            $hit = substr($hit, length("$root/")) if substr($hit, 0, length("$root/")) eq "$root/";
            push @findings, { phase => 1, key => $sequence++, text => "L10 $hit" };
        }
        return \@findings;
    },
};
