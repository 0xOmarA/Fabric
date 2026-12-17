# Keep logs redacted and network requests on the reviewed transport.
package Lint::Rule::L4;

use strict;
use warnings;

my $PRINT = Lint::pattern('(^|[^A-Za-z0-9_.])((Swift|Foundation|os)\.)?(print|debugPrint|NSLog|os_log)\(');
return {
    id => 'L4',
    wants => sub { $_[1] eq 'swift' && $_[0] =~ m{^Sources/} },
    scan => sub {
        my ($file) = @_;
        my $path = $file->rel;
        my @findings = map { { text => Lint::finding('L4', $path, $_, 'use the redacting logger') } }
            Lint::hits($file->nostr, $PRINT);
        unless ($path =~ m{^Sources/(FabricNet|FabricTestHarness)/}) {
            push @findings, map { { text => Lint::finding('L4', $path, $_, 'URLSession outside the network layer') } }
                Lint::hits($file->nostr, qr/URLSession/);
        }
        return (\@findings);
    },
};
