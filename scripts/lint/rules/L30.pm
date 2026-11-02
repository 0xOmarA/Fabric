# L30 Account directories (BB 3.1, 1.7; CR-W13-71): only the store's creation makes `accounts/<AccountKey>/`, and only
# the logout journal's wipe moves it away (EI 1.11). A folder created together with its missing parents brings a
# retired account directory back when the write comes after the wipe (a staged picture, a prepared file, a response
# body), and the other process's wipe lease then locks an `owner.lock` beside no store. So in the production targets of
# Sources/, a folder creation that may make intermediate folders (`withIntermediateDirectories:` followed by anything
# but `false`) is a finding outside the functions scripts/allow/L30.txt lists, which create folders outside the account
# directories (the data root, the caches, the temporary folder) or are the store's creation. A folder inside an account
# directory is made through FabricCore's `AccountFolder.create`, one level at a time and never the account directory
# itself. The test-code targets (FabricTest*, FabricBench, FabricHost, FabricTestDriver, FabricPlatformProbe, as L19
# names them) make scratch folders as they like. Each finding carries the function it sits in as its symbol, so an
# allowlist entry names one function. Patterns match the code view of Lint::SwiftText (comments removed, string
# contents blanked).
package Lint::Rule::L30;

use strict;
use warnings;
use Lint::SwiftText;

# The argument that lets a folder creation make the missing folders above it: any value but the literal `false`.
my $INTERMEDIATE = qr/(?<![A-Za-z0-9_])withIntermediateDirectories\s*:(?!\s*false(?![A-Za-z0-9_]))/a;
# The test-code targets of Sources/ (L19's set).
my $TEST_CODE = qr{^Sources/(?:FabricTest[A-Za-z]*|FabricBench|FabricHost|FabricTestDriver|FabricPlatformProbe)/};
# The message after the function's name.
my $MESSAGE = 'can bring a retired accounts/<AccountKey>/ back after the logout wipe; create folders inside an account directory '
    . 'with AccountFolder.create, or list a function that creates folders elsewhere in scripts/allow/L30.txt (BB 3.1)';

return {
    id => 'L30',
    bases => ['Sources'],
    lists => { allow => 1, debt => 0, folders => 0 },
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Sources/} && $rel !~ $TEST_CODE },
    scan => sub {
        my ($file) = @_;
        my $text = Lint::SwiftText::text($file);
        my $string = $text->{text};
        my @findings;
        while ($string =~ /$INTERMEDIATE/g) {
            my $at = $-[0];
            my $line = Lint::SwiftText::line_of($text, $at);
            my $function = Lint::SwiftText::function_before($string, $at);
            push @findings, {
                text => Lint::finding('L30', $file->rel, $line, "folder created with its missing parents in $function: $MESSAGE"),
                path => $file->rel, symbol => $function,
            };
        }
        return (\@findings);
    },
};
