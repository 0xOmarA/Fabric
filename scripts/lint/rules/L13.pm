# L13 Parking registration (BB 4.3): once a lane declares userParking .mayPark, FabricRuntimeTests (or
# FabricWorkTests) checks the registration against LaneClass.automatic.
package Lint::Rule::L13;

use strict;
use warnings;

my $MAY_PARK = Lint::pattern('(^|[^A-Za-z0-9_])mayPark([^A-Za-z0-9_]|$)');

return {
    id => 'L13',
    bases => ['Sources'],
    whole_tree => 1,
    wants => sub {
        my ($rel, $kind) = @_;
        return $kind eq 'swift' && $rel =~ m{^(?:Sources|Tests/FabricRuntimeTests|Tests/FabricWorkTests)/};
    },
    scan => sub {
        my ($file) = @_;
        my $code = $file->code;
        my $rel = $file->rel;
        if ($rel =~ m{^Sources/}) {
            return ([], (grep { $_ =~ $MAY_PARK } @$code) ? 'declares' : undef);
        }
        return ([]) unless grep { /mayPark/ } @$code;
        my $automatic = $rel =~ m{^Tests/FabricRuntimeTests/} ? qr/automatic/ : qr/automatic|Automatic/;
        return ([], (grep { $_ =~ $automatic } @$code) ? 'checks' : undef);
    },
    finish => sub {
        my ($context) = @_;
        my %seen = map { $_->[2] => 1 } @{ $context->{facts} };
        return [] unless $seen{declares};
        return [] if $seen{checks};
        return [{ text => Lint::finding('L13', 'Tests/FabricRuntimeTests', 1,
            'userParking .mayPark exists but FabricRuntimeTests has no registration check against LaneClass.automatic (BB 4.3)') }];
    },
};
