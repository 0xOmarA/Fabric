# L14 Edge and surface (ES1-ES4): `_matrix/media` only in MediaLocator.swift, no access_token= in a URL, no WebKit,
# and every SwiftUI control in FabricUI carries a text label or an accessibility label.
package Lint::Rule::L14;

use strict;
use warnings;

# The one file that may build media URLs.
our $MEDIA_LOCATOR = 'MediaLocator.swift';

my $MEDIA = Lint::pattern('_matrix/media');
my $TOKEN = Lint::pattern('access_token=');
my $WEBKIT = Lint::pattern('(^|[^A-Za-z0-9_])(WebKit|WKWebView)([^A-Za-z0-9_]|$)');
my $SWIFTUI = Lint::pattern('import[[:space:]]+SwiftUI');
my $CONTROL = qr/(^|[^A-Za-z0-9_.])(Button|Toggle|Image|TextField)[ \t]*(\(|\{)/;
my $LABELLED = qr/accessibilityLabel|accessibilityHidden\(true\)|Text\(|Label\(|decorative:/;
my $TITLED = qr/(Button|Toggle|TextField)[ \t]*\([ \t]*"/;

# The width of a line's leading blanks.
sub indent { my ($line) = @_; return $line =~ /^([ \t]*)/ ? length $1 : 0 }

return {
    id => 'L14',
    bases => ['Sources'],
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
        if ($rel =~ m{^Sources/FabricUI/} && Lint::hits($code, $SWIFTUI)) {
            for my $i (0 .. $#$code) {
                next unless $code->[$i] =~ $CONTROL;
                my $base = indent($code->[$i]);
                my $window = $code->[$i];
                for my $j ($i + 1 .. $#$code) {
                    my $trimmed = $code->[$j];
                    $trimmed =~ s/^[ \t]+//;
                    last if $trimmed eq '';
                    if (indent($code->[$j]) > $base || $trimmed =~ /^[.})]/) { $window .= "\n$code->[$j]" } else { last }
                }
                next if $window =~ $LABELLED || $window =~ $TITLED;
                push @findings, { phase => 1, text => Lint::finding('L14', $rel, $i + 1,
                    'SwiftUI control without a text label or accessibilityLabel (ES4)') };
            }
        }
        return (\@findings);
    },
};
