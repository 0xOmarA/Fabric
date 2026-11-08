# L30 Account directories (BB 3.1, 1.7; CR-W13-71): only the store's creation makes `accounts/<AccountKey>/`, and only
# the logout journal's wipe moves it away (EI 1.11). A folder created after the wipe brings a retired account directory
# back when it is the directory itself or is made together with its missing parents (a staged picture, a prepared file,
# a response body), and the other process's wipe lease then locks an `owner.lock` beside no store. So in the production
# targets of Sources/, every folder creation (a `createDirectory(` call, whatever its `withIntermediateDirectories:`,
# and POSIX `mkdir(` or `mkdirat(`) is a finding outside the functions scripts/allow/L30.txt lists: `AccountFolder.create`
# (FabricCore), which makes the folders inside an account directory one level at a time and never the directory itself,
# the store's creation, the acquisition's making of the account's cache directory under the lease (CR-W13-116), and the
# functions that create folders outside the account directories (the data root, the temporary folder). The test-code
# targets (FabricTest*, FabricBench, FabricHost, FabricHostKit, FabricTestDriver, FabricPlatformProbe, as L19 names
# them) make scratch folders as they like. Each finding carries as its symbol the innermost function whose body holds it
# (`-` for a stored property's initialiser or other code in no function), so an allowlist entry names one function and
# lifts nothing placed after it. Patterns match the code view of Lint::SwiftText (comments removed, string contents
# blanked).
package Lint::Rule::L30;

use strict;
use warnings;
use Lint::SwiftText;

# A folder creation: Foundation's `createDirectory(at:...)` and `createDirectory(atPath:...)`, POSIX `mkdir` and `mkdirat`.
my $CREATION = qr/(?<![A-Za-z0-9_])(?:createDirectory|mkdir|mkdirat)\s*\(/a;
# The test-code targets of Sources/ (L19's set).
my $TEST_CODE = qr{^Sources/(?:FabricTest[A-Za-z]*|FabricBench|FabricHost|FabricHostKit|FabricTestDriver|FabricPlatformProbe)/};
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
        while ($string =~ /$CREATION/g) {
            my $at = $-[0];
            my $line = Lint::SwiftText::line_of($text, $at);
            my $function = Lint::SwiftText::function_before($string, $at);
            push @findings, {
                text => Lint::finding('L30', $file->rel, $line, "folder created in $function: $MESSAGE"),
                path => $file->rel, symbol => $function,
            };
        }
        return (\@findings);
    },
};
