# L51: Visual literals belong to the design kit. Existing violations consume a counted allowance for that exact
# expression in that file. Changing a value, copying an expression, or introducing one in a new file fails.
package Lint::Rule::L51;

use strict;
use warnings;
use Lint::SwiftText;

my $NUMBER = qr/(?:0x[0-9a-fA-F_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d[\d_]*)?|\.\d[\d_]*)(?![\w.])/a;
my $LABEL = qr/(?:x|y|size|width|height|minWidth|minHeight|maxWidth|maxHeight|spacing|padding|inset|radius|cornerRadius|lineWidth|borderWidth|fontSize|pointSize|ofSize|lineSpacing|kern|minimumWidth|minimumHeight|red|green|blue|white|hue|saturation|brightness|opacity|alpha|hex)/a;
my $METRIC = qr/\w*(?:Width|Height|Size|Side|Spacing|Padding|Inset|Radius|Gap|Pitch|Indent|Margin|Diameter|Gutter|Offset|Top|Bottom|Lead|Trail|Thickness)\w*/ai;
my $ARGUMENT = qr/
    (?: \b(?:NSColor|CGColor|Color|SRGBValue|NSFont|UIFont)\s*\(
      | \b$LABEL\s*(?::|=)
      | \b(?:let|var)\s+$METRIC\s*(?::\s*(?:CGFloat|Double|Int)\s*)?=
      | \b(?:padding|cornerRadius|opacity|withAlphaComponent|withAlpha|offset|insetBy|font|systemFont|fixedSize|shadow|strokeBorder)\s*\(
    )
    \s*[+-]?\s*
    /aix;
my $INK = qr/\b(?:white|black|red|orange|yellow|green|blue|purple|gray|grey|brown|pink|indigo|teal|cyan|mint)\b/a;
my $NAMED = qr/
    \b(?:NSColor|Color)\s*\.\s*$INK |
    \b(?:textColor|backgroundColor|foregroundColor|tintColor|fillColor|strokeColor)\s*=\s*\.\s*$INK |
    \b(?:foregroundStyle|foregroundColor|background|tint|fill|stroke)\s*\(\s*\.\s*$INK
    /ax;

# Read the migration record once, before workers fork.
my %debt;
sub prepare {
    my $path = "$Lint::ROOT/scripts/debt/component-style.tsv";
    return unless -e $path;
    my $content = Lint::slurp($path);
    die "read $path: $!" unless defined $content;
    for my $line (split /\n/, $content) {
        next if $line =~ /^(?:#|\s*$)/;
        my ($file, $count, $expression) = split /\t/, $line, 3;
        die "invalid component style debt: $line" unless defined $expression && $count =~ /^[1-9]\d*$/ && !exists $debt{$file}{$expression};
        $debt{$file}{$expression} = $count;
    }
}

return {
    id => 'L51',
    bases => ['Sources/FabricUI', 'Sources/FabricAppRole', 'Sources/FabricTextLayout'],
    wants => sub {
        my ($path, $kind) = @_;
        return $kind eq 'swift' && $path =~ m{^Sources/(?:FabricUI|FabricAppRole|FabricTextLayout)/};
    },
    prepare => \&prepare,
    scan => sub {
        my ($file) = @_;
        return ([]) if $file->rel =~ m{^Sources/FabricUI/Design/};
        my $code = Lint::SwiftText::text($file);
        my $text = $code->{text};
        my %remaining = %{ $debt{$file->rel} // {} };
        my @findings;
        while ($text =~ /(?:$ARGUMENT($NUMBER)|$NAMED)/g) {
            my ($start, $number, $expression) = ($-[0], $1, $&);
            # A zero origin, zero size for collapsed layout, and AppKit's native font size sentinel have no design metric.
            next if defined $number && $number eq '0' && $expression !~ /\b(?:opacity|alpha|red|green|blue|white)\b/i;
            $expression =~ s/\s+//g;
            if (($remaining{$expression} // 0) > 0) {
                $remaining{$expression}--;
                next;
            }
            push @findings, { text => Lint::finding('L51', $file->rel, Lint::SwiftText::line_of($code, $start),
                "visual literal [$expression]; use its named design token") };
        }
        return (\@findings);
    },
};
