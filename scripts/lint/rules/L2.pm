# L2 Memory safety (BB 1.6): the `unsafe` keyword appears only in the island files.
package Lint::Rule::L2;

use strict;
use warnings;

# Files that hold `unsafe`, as BB 1.6 lists them, one path per file (no folders, so a file of a listed module that
# needs no unsafe code stays checked). A file belongs here only when a C or Objective-C interface leaves no safe form
# on the toolchain: it holds those calls behind functions that take and return plain Swift values, and its `Safety:`
# doc paragraph and its BB 1.6 row say why the call is needed and what keeps it safe. Test files are compiled with
# `.strictMemorySafety()` too, so an entry may name one.
our @ISLAND_FILES = (
    'Sources/FabricSQLite/SQLiteConnection.swift',
    'Sources/FabricSQLite/SQLiteStatement.swift',
    'Sources/FabricSQLite/SQLiteTestVFS.swift',
    'Sources/FabricSQLite/SealedPageVFS.swift',
    'Sources/FabricSQLite/FTS5Bridge.swift',
    'Sources/FabricStore/Isolation/StoreExecutors.swift',
    'Sources/FabricCrypto/Primitives/CommonCryptoShim.swift',
    'Sources/FabricCrypto/Primitives/SharedSecretBytes.swift',
    'Sources/FabricAccount/Keychain/KeychainCalls.swift',
    'Sources/FabricAccount/Platform/HostIdentity.swift',
    'Sources/FabricTextLayout/CoreTextBridge.swift',
    'Sources/FabricCallMedia/Capture/SyntheticFrameSource.swift',
    'Sources/FabricCore/Process/ProcessKernelCalls.swift',
    'Sources/FabricCore/Names/ConfusableSkeletonIsland.swift',
    'Sources/FabricSync/Send/Media/Prepare/CipherDataIsland.swift',
    'Sources/FabricAccount/CodeIdentity/ProcessCodeCalls.swift',
    'Sources/FabricMCPRelay/Files/RelayFileCalls.swift',
    'Sources/FabricMCPBridge/OwnSignature.swift',
    'Sources/FabricCallMedia/Engine/SilentAudioIsland.swift',
    'Sources/FabricTestDriver/Accessibility/AccessibilityCalls.swift',
    'Sources/FabricTestDriver/Capture/CaptureColourIsland.swift',
    'Sources/FabricPlatform/SuiteDriver/MenuPopUpIsland.swift',
    'Sources/FabricPlatform/SuiteDriver/SuiteDriverIsland.swift',
    'Sources/FabricUI/Frame/DisplayIdentity.swift',
    'Sources/FabricUI/Accessibility/AccessibilityNotificationIsland.swift',
    'Sources/FabricUI/Focus/KeyViewLinkIsland.swift',
    'Sources/FabricUI/Media/RenderedPeakIsland.swift',
    'Sources/FabricMedia/Attachments/QuarantineAttributeIsland.swift',
    'Sources/FabricTestHarness/Process/KernelCallsIsland.swift',
    'Tests/FabricComponentsTests/CenteredText/CaretIsland.swift',
    'Tests/FabricDesignTests/Support/ViewTreeIsland.swift',
    'Tests/Platform/AgentAccess/Probes/ForgingClientCalls.swift',
);

my $UNSAFE = Lint::pattern('(^|[^A-Za-z0-9_])unsafe([^A-Za-z0-9_]|$)');
my $FLAGS = Lint::pattern('unsafeFlags');
my $MESSAGE = 'the unsafe keyword outside the island files of BB 1.6';

# Whether a repository-relative path is an island file.
sub island {
    my ($rel) = @_;
    for my $island (@ISLAND_FILES) {
        return 1 if $rel eq $island;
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
