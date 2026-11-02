# L1 Imports (BB 1.1): a Sources target imports only its direct dependencies (from `swift package dump-package`)
# and the frameworks its row allows; the test-support targets never import Testing.
package Lint::Rule::L1;

use strict;
use warnings;
use JSON::PP ();

# Frameworks BB 1.1 allows a target to import besides its direct dependencies. Foundation, os and Synchronization
# are allowed in every target but the dispatching executable: BB 1.1 is silent on them, yet under
# MemberImportVisibility a file that calls `Log.<category>.info` or uses `privacy:` must itself import os (Log
# returns an os.Logger), and a Mutex-backed source such as AttentionFacts' lives in Synchronization.
my $COMMON = 'Foundation os Synchronization';
my %FRAMEWORKS = (
    Fabric => '',
    FabricSQLite => "$COMMON SQLite3 Dispatch",
    FabricCrypto => "$COMMON CryptoKit CommonCrypto",
    FabricStore => "$COMMON CryptoKit",
    FabricTestHarness => "$COMMON Network",
    FabricTestScratch => "$COMMON System",
    FabricTestScratchTesting => "$COMMON Testing",
    FabricNet => "$COMMON Network CryptoKit",
    FabricAccount => "$COMMON Security",
    FabricMedia => "$COMMON ImageIO AVFoundation UniformTypeIdentifiers CoreGraphics CoreVideo CryptoKit",
    FabricSync => "$COMMON ImageIO CoreGraphics UniformTypeIdentifiers",
    FabricTextLayout => "$COMMON CoreText CoreGraphics",
    FabricCallMedia => "$COMMON AVFoundation CoreMedia CoreVideo ScreenCaptureKit",
    FabricPlatform => "$COMMON AppKit CoreGraphics UserNotifications ServiceManagement OSLog Network CoreLocation",
    FabricPresentation => "$COMMON Observation",
    FabricUI => "$COMMON AppKit SwiftUI QuartzCore AVKit QuickLookUI AuthenticationServices CoreImage",
    FabricAgentRole => "$COMMON AppKit",
    FabricAppRole => "$COMMON AppKit",
    FabricPlatformProbe => "$COMMON AppKit UserNotifications ServiceManagement Security",
    FabricTestDriver => "$COMMON AppKit ApplicationServices CoreGraphics",
    FabricMCP => "$COMMON CryptoKit",
    FabricMCPTesting => "$COMMON CryptoKit",
    FabricMCPBridge => "$COMMON Security Dispatch",
    FabricHost => "$COMMON Network",
);

# An import declaration, with attributes and an access level, as the former grep matched it.
my $IMPORT = Lint::pattern('^[[:space:]]*(@[A-Za-z_]+(\([^)]*\))?[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+[A-Za-z]');
# The imported module of a `<line>:<code>` hit (the former sed's \1 and \8).
my $MODULE = Lint::pattern('^([0-9]+):[[:space:]]*(@[A-Za-z_]+(\([^)]*\))?[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((struct|class|enum|protocol|typealias|func|var|let)[[:space:]]+)?([A-Za-z0-9_]+).*');

# The target folder of a file directly inside a visible folder of Sources.
sub target_of {
    my ($rel) = @_;
    return $rel =~ m{^Sources/([^/.][^/]*)/} ? $1 : undef;
}

return {
    id => 'L1',
    bases => ['Sources'],
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && defined target_of($rel) },
    scan => sub {
        my ($file) = @_;
        my $code = $file->code;
        my @imports;
        for my $number (Lint::hits($code, $IMPORT)) {
            my $hit = "$number:$code->[$number - 1]";
            if ($hit =~ $MODULE) { push @imports, [$1, $8] }
        }
        return ([], \@imports);
    },
    tools => sub {
        my ($context) = @_;
        return () unless -d "$context->{root}/Sources";
        my @scratch = defined $context->{scratch_path} ? ('--scratch-path', $context->{scratch_path}) : ();
        return {
            name => 'dump-package',
            run => sub {
                my ($tools) = @_;
                return $tools->run([
                    'swift', 'package', '--package-path', $context->{root}, '--cache-path', $context->{cache_path},
                    @scratch, 'dump-package',
                ]);
            },
        };
    },
    finish => sub {
        my ($context) = @_;
        my $dump = $context->{jobs}{'dump-package'};
        return [] unless $dump;
        my $result = $dump->{result};
        if (!$result || !$result->{ok}) {
            my $message = Lint::slurp($result ? $result->{err} : '') // '';
            return [{ text => Lint::finding('L1', 'Package.swift', 1,
                'swift package dump-package failed: ' . Lint::characters($message, 300)) }];
        }
        my $package = eval { JSON::PP->new->decode(Lint::slurp($result->{out}) // '') };
        if (ref $package ne 'HASH' || ref $package->{targets} ne 'ARRAY') {
            $context->{error}->('swift package dump-package printed no package description');
            return [];
        }
        my %deps;
        for my $target (@{ $package->{targets} }) {
            next unless ref $target eq 'HASH' && defined $target->{name};
            my @names;
            for my $dependency (@{ $target->{dependencies} || [] }) {
                my $named = $dependency->{byName} || $dependency->{target} || $dependency->{product};
                push @names, ref $named eq 'ARRAY' && defined $named->[0] ? $named->[0] : '';
            }
            $deps{ $target->{name} } //= join(' ', @names);
        }
        my @findings;
        for my $fact (@{ $context->{facts} }) {
            my ($key, $rel, $imports) = @$fact;
            my $target = target_of($rel);
            my $deps = $deps{$target} // '';
            $deps =~ s/^\s+//;
            $deps =~ s/\s+$//;
            my $frameworks = exists $FRAMEWORKS{$target} ? $FRAMEWORKS{$target} : $COMMON;
            my $allowed = " $deps $target $frameworks Swift _Concurrency ";
            for my $import (@$imports) {
                my ($line, $module) = @$import;
                if (index($allowed, " $module ") < 0) {
                    push @findings, { key => $key, text => Lint::finding('L1', $rel, $line,
                        "$target imports $module, which is neither a direct dependency nor an allowed framework") };
                }
                if ($module eq 'Testing' && $target =~ /^(FabricTestHarness|FabricTestDoubles|FabricTestScratch|FabricTestTime|FabricTestStore|FabricTestServer)$/) {
                    push @findings, { key => $key, text => Lint::finding('L1', $rel, $line, "test-support target $target imports Testing") };
                }
            }
        }
        return \@findings;
    },
};
