# L27 Test-only APIs in production (BB 1.7; docs/TESTING.md section 2 "Stores" and "Crash injection", section 3):
# the test VFS, the store templates and the crash scopes' test actions are compiled into production modules only
# because they hook below a module boundary (the SQLite VFS, the crash points), so no production target names them
# outside scripts/allow/L27.txt:
#
# - the test VFS and its worlds (FabricSQLite): `SQLiteTestVFS`, `SQLiteTestWorld`, `SQLiteFaultRule`,
#   `SQLiteIOFault`, `SQLiteSyncLedger`, `PowerLossModel`, `PowerLossTracking`;
# - the store templates: `StoreTemplates`, `StoreTemplateFailure`;
# - a crash scope's test actions (FabricCore): `CrashScopeRule`, `CrashScopeAction`, `CrashPause` and
#   `CrashPoints.withRules`, which arm `fail`, `halt`, `observe` and `pause`;
# - an import of a test-support module (`FabricTest*`, `FabricMCPTesting`).
#
# A production target is every Sources/ target but the test-support targets of Lint::SwiftText and the test-only
# executables and their library: FabricHost and FabricHostKit (the test host), FabricBench (report-only benchmarks) and
# FabricPlatformProbe (the opt-in platform probe). A new target is production until it is named here. The production
# hooks the crash worlds rely on (`CrashPoints.scope`, `WorldHeldLock`, `CrashBoundary`) are not test actions and stay
# allowed. Matched on the code view (comments gone, string contents blanked). Each finding's symbol is the name it
# found (`SQLiteTestVFS`, `CrashPoints.withRules`, `import FabricTestStore`), so an allowlist entry
# `path:name  # tag: reason` lifts one name in one file, and an entry `path  # tag: reason` a whole file.
#
# Every allowlist entry's reason starts with a tag (Lint::Tags):
#
# - `shim:` the file that declares the test-only machinery inside its production module (the test VFS, its world and
#   ledger, the power-loss model, the crash scope).
# - `test-process:` production code that recognises a test process in debug builds and installs or requires the test
#   VFS there; release builds never reach it.
package Lint::Rule::L27;

use strict;
use warnings;
use Lint::SwiftText;
use Lint::Tags;

# The tags of allowlist reasons (Lint::Tags); none takes a value.
my %TAGS = map { $_ => 1 } qw(shim test-process);

# The Sources/ targets that are not production besides the test-support targets of Lint::SwiftText.
our @TEST_ONLY_TARGETS = qw(FabricHost FabricHostKit FabricBench FabricPlatformProbe);
my %NOT_PRODUCTION = map { $_ => 1 } (@Lint::SwiftText::TEST_SUPPORT_TARGETS, @TEST_ONLY_TARGETS);

# The test-only type names, each found as a whole word.
my @NAMES = qw(SQLiteTestVFS SQLiteTestWorld SQLiteFaultRule SQLiteIOFault SQLiteSyncLedger PowerLossModel
    PowerLossTracking StoreTemplates StoreTemplateFailure CrashScopeRule CrashScopeAction CrashPause);
my $NAME = do { my $alternatives = join('|', @NAMES); qr/(?<![A-Za-z0-9_])($alternatives)(?![A-Za-z0-9_])/a };

# The message tail every finding shares.
my $WHY = 'production code never reaches test-only machinery (docs/TESTING.md 2)';

# production($rel): whether a repository-relative Swift path belongs to a production target.
sub production {
    my ($rel) = @_;
    return 0 unless $rel =~ m{^Sources/([^/]+)/};
    return $NOT_PRODUCTION{$1} ? 0 : 1;
}

return {
    id => 'L27',
    bases => ['Sources'],
    lists => { allow => 1, debt => 0, folders => 0 },
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && production($rel) },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $text = Lint::SwiftText::text($file);
        my $string = $text->{text};
        my @findings;
        my $add = sub {
            my ($at, $symbol, $message) = @_;
            my $line = Lint::SwiftText::line_of($text, $at);
            push @findings, {
                at => $at, path => $rel, symbol => $symbol,
                text => Lint::finding('L27', $rel, $line, "$symbol: $message; $WHY"),
            };
        };
        while ($string =~ /$NAME/g) {
            $add->($-[1], $1, 'a test-only API of the test VFS, the store templates or a crash scope\'s test actions in a production target');
        }
        while ($string =~ /(?<![A-Za-z0-9_])(CrashPoints)\s*\.\s*withRules(?![A-Za-z0-9_])/ga) {
            $add->($-[1], 'CrashPoints.withRules', 'arms a crash scope\'s test actions (fail, halt, observe, pause) from a production target');
        }
        while ($string =~ /^[\t ]*(?:@[A-Za-z_]+[\t ]+)*(?:(?:package|internal|public|private|fileprivate)[\t ]+)?(import)[\t ]+(?:(?:struct|class|enum|protocol|func|var|let|typealias)[\t ]+)?((?:FabricTest[A-Za-z0-9_]*|FabricMCPTesting))(?![A-Za-z0-9_])/mga) {
            $add->($-[1], "import $2", "imports the test-support module $2 into a production target");
        }
        @findings = sort { $a->{at} <=> $b->{at} } @findings;
        delete $_->{at} for @findings;
        return (\@findings);
    },
    finish => sub {
        my ($context) = @_;
        my $changed = $context->{changed};
        return [] if $changed && !$changed->{'scripts/allow/L27.txt'};
        return [Lint::Tags::check($context, 'L27', \%TAGS)];
    },
};
