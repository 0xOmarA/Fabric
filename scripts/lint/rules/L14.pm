# Keep access tokens out of URLs and refuse embedded web views.
package Lint::Rule::L14;

use strict;
use warnings;

# The one file that may build media URLs.
our $MEDIA_LOCATOR = 'MediaLocator.swift';

my $MEDIA = Lint::pattern('_matrix/media');
my $TOKEN = Lint::pattern('access_token=');
my $WEBKIT = Lint::pattern('(^|[^A-Za-z0-9_])(WebKit|WKWebView)([^A-Za-z0-9_]|$)');
return {
    id => 'L14',
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Sources/} },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $code = $file->code;
        my @findings;
        my ($name) = $rel =~ m{([^/]*)\z};
        if ($name ne $MEDIA_LOCATOR) {
            push @findings, map { { text => Lint::finding('L14', $rel, $_, '_matrix/media outside MediaLocator.swift (ES1)') } } Lint::hits($code, $MEDIA);
        }
        push @findings, map { { text => Lint::finding('L14', $rel, $_, 'access_token= in a URL (ES2)') } } Lint::hits($code, $TOKEN);
        push @findings, map { { text => Lint::finding('L14', $rel, $_, 'WebKit is not used (ES3)') } } Lint::hits($code, $WEBKIT);
        return (\@findings);
    },
};
