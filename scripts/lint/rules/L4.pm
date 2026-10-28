# L4 Forbidden APIs (BB 7, Laws 13, 14, 24): no print-style logging anywhere in Sources; wall-clock Date only in
# the presentation targets and log export; locale-sensitive APIs only in the presentation targets; URLSession only
# in FabricNet and FabricTestHarness.
package Lint::Rule::L4;

use strict;
use warnings;

# Targets where wall-clock Date is allowed, and the file names (LogExport*.swift) that may read it anywhere.
our @DATE_EXEMPT = ('FabricPresentation', 'FabricUI');
our $DATE_SKIP_NAME = qr/^LogExport.*\.swift\z/s;
# Targets where locale-sensitive APIs are allowed.
our @LOCALE_EXEMPT = ('FabricPresentation', 'FabricUI');
# Targets where URLSession is allowed.
our @URLSESSION_EXEMPT = ('FabricNet', 'FabricTestHarness');

# The checks in the order the findings print: each one goes over every Sources file before the next starts.
my @CHECKS = (
    {
        regex => Lint::pattern('(^|[^A-Za-z0-9_.])((Swift|Foundation|os)\.)?(print|debugPrint|NSLog|os_log)\('),
        message => 'forbidden logging call, use os.Logger through Log (BB 7)',
        exempt => [],
    },
    {
        regex => Lint::pattern('(^|[^A-Za-z0-9_])Date\(\)|(^|[^A-Za-z0-9_])Date\.now'),
        message => 'wall-clock Date outside FabricPresentation, FabricUI and log export (Law 14)',
        exempt => \@DATE_EXEMPT,
        skip_name => \$DATE_SKIP_NAME,
    },
    {
        regex => Lint::pattern('localizedLowercase|lowercased\(with:|uppercased\(with:|capitalized\(with:|NumberFormatter|DateFormatter|Locale\.current|String\(format:'),
        message => 'locale-sensitive API outside FabricPresentation and FabricUI (Law 24)',
        exempt => \@LOCALE_EXEMPT,
    },
    {
        regex => Lint::pattern('URLSession'),
        message => 'URLSession outside FabricNet and FabricTestHarness (Law 13)',
        exempt => \@URLSESSION_EXEMPT,
    },
);

return {
    id => 'L4',
    bases => ['Sources'],
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Sources/} },
    scan => sub {
        my ($file) = @_;
        my ($target) = $file->rel =~ m{^Sources/([^/]*)};
        my ($name) = $file->rel =~ m{([^/]*)\z};
        my @findings;
        for my $phase (0 .. $#CHECKS) {
            my $check = $CHECKS[$phase];
            next if grep { $_ eq $target } @{ $check->{exempt} };
            next if $check->{skip_name} && defined ${ $check->{skip_name} } && $name =~ ${ $check->{skip_name} };
            push @findings, map { { phase => $phase, text => Lint::finding('L4', $file->rel, $_, $check->{message}) } }
                Lint::hits($file->nostr, $check->{regex});
        }
        return (\@findings);
    },
};
