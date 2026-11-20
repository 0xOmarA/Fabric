# L52: An implementation in the component catalogue owns its drawing and binding calls. Screen files use the
# component's entry points. A component records the calls and declarations that would bypass those entry points.
package Lint::Rule::L52;

use strict;
use warnings;
use JSON::PP qw(decode_json);
use Lint::SwiftText;

my @components;

# Use the same catalogue the inventory test reads.
sub prepare {
    my $path = "$Lint::ROOT/docs/design/component-inventory.json";
    return unless -e $path;
    my $data = Lint::slurp($path);
    die "read $path: $!" unless defined $data;
    @components = map {
        my %owners = map { $_ => 1 } @{$_->{owners}};
        my $pattern = $_->{bypass};
        +{ name => $_->{name}, owners => \%owners, matcher => qr/$pattern/a };
    } @{decode_json($data)};
}

return {
    id => 'L52',
    bases => ['Sources'],
    wants => sub { return $_[1] eq 'swift' && $_[0] =~ m{^Sources/} },
    prepare => \&prepare,
    scan => sub {
        my ($file) = @_;
        my $code = Lint::SwiftText::text($file);
        my $text = $code->{text};
        my @findings;
        for my $component (@components) {
            next if $component->{owners}{$file->rel};
            while ($text =~ /$component->{matcher}/g) {
                push @findings, { text => Lint::finding('L52', $file->rel, Lint::SwiftText::line_of($code, $-[0]),
                    "use $component->{name}; this draws or binds it outside its owner") };
            }
        }
        return (\@findings);
    },
};
