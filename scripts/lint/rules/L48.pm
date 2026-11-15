# L48 Numbers from the wire (hostile-input audit A10; BB 1.7): every integer a server or another person sends is brought
# into a sane range where it is decoded (`WireNumber` of FabricCore: a count is never negative nor above a billion, a
# duration never negative nor above a century, a timestamp inside 1970 to 9999, any other integer inside canonical
# JSON's range), so no arithmetic on it afterwards can trap. A count of `Int64.max` summed by the Dock badge once
# stopped the app at every launch.
#
# In the production targets of Sources/ (not the test-support targets of Lint::SwiftText, FabricBench, FabricHostKit,
# FabricAgentAccessFixtures), a line that decodes an integer from JSON (`Int64.self`, `Int.self` and the other fixed
# widths, `.int64()`, or in a wire model an assignment `name = HintField.read(` to a property the file declares
# `HintField<Int64>`, which decodes an integer without naming it) is a finding unless it goes through `WireNumber.` or `HintField.readCount(` on the same line, when
# it is
#
# - in a wire model, Sources/FabricProtocol/ or Sources/FabricAPI/ (FabricAPI's generated models get theirs from
#   scripts/gen-endpoints.rb);
# - anywhere else, a member the wire names: a snake_case key (`"origin_server_ts"`, `"last_active_ago"`), `"age"` or
#   `"ts"`. The app's own stored payloads use camelCase keys and are not the wire's.
#
# Matched on the code view with string literals kept and comments removed. Each finding's symbol is the decoded key, or
# for a bare `.int64()` of a member read before the function it sits in (Lint::SwiftText::function_before), so an entry
# of scripts/allow/L48.txt, `path:symbol  # reason`, lifts one member or one function of one file: a value the app
# wrote itself, a number another bound already holds.
package Lint::Rule::L48;

use strict;
use warnings;
use Lint::SwiftText;

# An integer decode on one line.
my $DECODE = qr/(?<![A-Za-z0-9_])(?:U?Int(?:64|32|16|8)?)\.self|\.int64\(\)/a;
# What brings it into range.
my $BOUNDED = qr/WireNumber\.|HintField\.readCount\(/a;
# The wire's own member names outside the wire models.
my $WIRE_KEY = qr/^(?:[a-z0-9.]+_[a-z0-9_.]+|age|ts)$/a;
# Production targets that are not shipped code.
my %EXEMPT = map { $_ => 1 } qw(FabricBench FabricHostKit FabricAgentAccessFixtures);

return {
    id => 'L48',
    bases => ['Sources'],
    lists => { allow => 1, debt => 0, folders => 0 },
    wants => sub {
        my ($rel, $kind) = @_;
        return 0 unless $kind eq 'swift' && $rel =~ m{^Sources/([^/]+)/};
        return !$EXEMPT{$1} && !Lint::SwiftText::is_test_code($rel);
    },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $model = $rel =~ m{^Sources/(?:FabricProtocol|FabricAPI)/} ? 1 : 0;
        my $lines = Lint::SwiftText::full($file);
        my $code = Lint::SwiftText::text($file);
        my %hinted = map { $_ => 1 } join("\n", @$lines) =~ /\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*HintField<Int64>/ga;
        my @findings;
        for my $index (0 .. $#$lines) {
            my $line = $lines->[$index];
            my $hint = $model && $line =~ /\b([A-Za-z_][A-Za-z0-9_]*)\s*=\s*HintField\.read\(/a && $hinted{$1};
            next unless $hint || $line =~ $DECODE;
            next if $line =~ $BOUNDED;
            my ($key) = $line =~ /(?:at:\s*|member\(\s*|\(\s*)"([^"]*)"/a;
            next unless $model || (defined $key && $key =~ $WIRE_KEY);
            my $symbol = defined $key ? $key : Lint::SwiftText::function_before($code->{text}, $code->{starts}[$index]);
            push @findings, {
                text => Lint::finding('L48', $rel, $index + 1,
                    "an integer from the wire decoded without a bound ($symbol); bring it into range with WireNumber "
                    . '(count, milliseconds, instant, pinnedInstant or integer) where it is decoded'),
                path => $rel, symbol => $symbol,
            };
        }
        return (\@findings);
    },
};
