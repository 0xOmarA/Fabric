# L47 Values printed in clear (requirement 8, "Logging"; BB 7.2): in Sources/, a `.public` interpolation of a log line
# does not build its text from a value by printing it. The compiler already refuses `\(value, privacy: .public)` for a
# type not marked `PublicLogValue`; a call site can still turn any value into a `String` first, and a `String` is
# public when the line says so. Findings, one per interpolation, in Swift code with its comments removed:
#
# - `String(describing:` or `String(reflecting:` inside the interpolation: reflection prints every payload, identifiers,
#   server text and key bytes included;
# - `.description`, `.debugDescription` or `.localizedDescription` inside it: an arbitrary type's own rendering, or
#   Foundation's sentence, which quotes file paths;
# - a string literal inside it (`"\(x)"`, `"..." + x`): text built from values the line cannot vouch for;
# - `dump(`.
#
# The ways that remain: `\(cases: value)` (its case names and numbers in clear, its identifiers hashed, its text
# redacted), a `PublicLogValue`, or a `String` the call site takes from a named property (a raw value, a case name).
# There is no allowlist: a type whose rendering is safe conforms to `PublicLogValue`, a review the conformance records.
package Lint::Rule::L47;

use strict;
use warnings;

# One `.public` interpolation: `\(` then an expression with up to three levels of nested parentheses, then the privacy.
my $INTERPOLATION = qr/\\\(((?:[^()]|\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\))*?),\s*privacy:\s*\.public\s*\)/a;

# What the expression must not hold, with the finding's name of it.
my @FORBIDDEN = (
    [qr/String\(\s*(?:describing|reflecting)\s*:/a, 'String(describing:) prints a value by reflection'],
    [qr/\.(?:description|debugDescription|localizedDescription)(?![A-Za-z0-9_])/a, 'a description prints a value its own way'],
    [qr/"/a, 'a string literal builds text from values'],
    [qr/(?<![A-Za-z0-9_.])dump\(/a, 'dump( prints a value by reflection'],
);

# The message tail every finding shares.
my $WHY = 'in a .public log interpolation; log it with \\(cases: value), a PublicLogValue, or a private or hashed privacy (requirement 8)';

return {
    id => 'L47',
    bases => ['Sources'],
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Sources/} },
    scan => sub {
        my ($file) = @_;
        my @findings;
        my $lines = $file->code;
        for my $index (0 .. $#$lines) {
            my $line = $lines->[$index];
            while ($line =~ /$INTERPOLATION/g) {
                my $expression = $1;
                for my $check (@FORBIDDEN) {
                    my ($regex, $name) = @$check;
                    if ($expression =~ $regex) {
                        push @findings, { text => Lint::finding('L47', $file->rel, $index + 1, "$name $WHY") };
                        last;
                    }
                }
            }
        }
        return (\@findings);
    },
};
