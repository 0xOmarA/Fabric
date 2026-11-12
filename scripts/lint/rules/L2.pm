# L2 Memory safety (BB 1.6): the `unsafe` keyword appears only in the island files.
package Lint::Rule::L2;

use strict;
use warnings;

# Files that hold `unsafe` (BB 1.6 lists only Sources files and no Tests file; an entry for a test file would
# belong here because test targets are compiled with `.strictMemorySafety()` too). An entry ending in `/` is a folder.
our @ISLAND_FILES = (
    'Sources/FabricSQLite/',
    'Sources/FabricStore/Isolation/StoreExecutors.swift',
    'Sources/FabricCrypto/Primitives/CommonCryptoShim.swift',
    'Sources/FabricCrypto/Primitives/SharedSecretBytes.swift',
    'Sources/FabricAccount/Keychain/KeychainCalls.swift',
    'Sources/FabricSync/Send/Media/Prepare/CipherDataIsland.swift',
    'Sources/FabricAccount/Platform/HostIdentity.swift',
    'Sources/FabricAccount/CodeIdentity/ProcessCodeCalls.swift',
    'Sources/FabricMCPRelay/Files/PosixRelayFiles.swift',
    'Sources/FabricMCPBridge/OwnSignature.swift',
    'Sources/FabricTextLayout/CoreTextBridge.swift',
    'Sources/FabricCallMedia/Capture/SyntheticFrameSource.swift',
    'Sources/FabricCallMedia/Engine/TransceiverDirectionIsland.swift',
    'Sources/FabricCallMedia/Engine/SilentAudioIsland.swift',
    'Sources/FabricTestDriver/Accessibility/AccessibilityCalls.swift',
    'Sources/FabricTestDriver/Capture/CaptureColourIsland.swift',
    'Sources/FabricUI/Accessibility/AccessibilityNotificationIsland.swift',
    'Sources/FabricUI/Focus/KeyViewLinkIsland.swift',
    'Sources/FabricUI/Media/RenderedPeakIsland.swift',
    'Sources/FabricHostKit/Environment/OwnFootprintIsland.swift',
    'Sources/FabricAppRole/Launch/OwnFootprintIsland.swift',
    'Sources/FabricTestHarness/Process/OwnFootprintIsland.swift',
    'Sources/FabricTestHarness/Process/KernelCallsIsland.swift',
    'Tests/FabricDesignTests/Support/ViewTreeIsland.swift',
    'Tests/FabricTestScratchTests/EnvironmentIsland.swift',
);

my $UNSAFE = Lint::pattern('(^|[^A-Za-z0-9_])unsafe([^A-Za-z0-9_]|$)');
my $FLAGS = Lint::pattern('unsafeFlags');
my $MESSAGE = 'the unsafe keyword outside the island files of BB 1.6';

# Whether a repository-relative path is an island file or lies in an island folder.
sub island {
    my ($rel) = @_;
    for my $island (@ISLAND_FILES) {
        if ($island =~ m{/$}) { return 1 if substr($rel, 0, length $island) eq $island }
        elsif ($rel eq $island) { return 1 }
    }
    return 0;
}

return {
    id => 'L2',
    bases => ['Sources', 'Tests'],
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' },
    scan => sub {
        my ($file) = @_;
        return ([]) if island($file->rel);
        my $nostr = $file->nostr;
        my @findings;
        for my $number (Lint::hits($nostr, $UNSAFE)) {
            next if $nostr->[$number - 1] =~ $FLAGS;
            push @findings, { text => Lint::finding('L2', $file->rel, $number, $MESSAGE) };
        }
        return (\@findings);
    },
};
