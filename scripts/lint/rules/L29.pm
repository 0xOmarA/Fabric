# L29 Design tokens (DESIGN.md 2.1, 5.5; CR-W14-31, renumbered from L17 by docs/TESTING.md section 3): outside
# Sources/FabricUI/Design/, no file of FabricUI or FabricAppRole names a literal colour, font size or SF Symbol for a
# role of DESIGN.md section 2. Colours: AppKit's named colours (`NSColor.systemRed`, `.labelColor`, `NSColor.white`),
# `NSColor` and `CGColor` built from number literals, SwiftUI's `Color.red`, `Color(red:)` and
# `.foregroundStyle(.red)`; SwiftUI's hierarchical styles (`.secondary`) stay allowed, they are the system's own.
# Font sizes: `ofSize:`, `pointSize:`, `.system(size:` and `withSize(` with a number literal. Symbols: a string
# literal passed as `systemSymbolName:`, `systemImage:`, `systemName:` or `symbolName:`. Each goes through
# `FabricColor`, `FabricFont`, `FabricMetric` or `FabricSymbol`.
# Glass and materials (DESIGN.md 2.9.5, 2.9.7 rule 5, 2.9.13; R3-1, W14.16): no view outside the folder creates an
# `NSVisualEffectView` (`NSVisualEffectView(`), uses SwiftUI's `Material` (`Material.`, `.ultraThinMaterial`,
# `.thinMaterial`, `.regularMaterial`, `.thickMaterial`, `.ultraThickMaterial`, `.bar` as a material) or sets a tint on
# a glass view (`tintColor =` in a file that names `NSGlassEffectView`); Fabric's list frost is drawn, never sampled,
# and tint on glass comes only from `tintProminence` and `bezelColor` on the controls 2.9.2 names.
package Lint::Rule::L29;

use strict;
use warnings;

# The folder that defines the design roles and may name literal values.
our $DESIGN_FOLDER = 'Sources/FabricUI/Design/';

my $COLOUR_NAMES = 'system(Red|Orange|Yellow|Green|Mint|Teal|Cyan|Blue|Indigo|Purple|Pink|Brown|Gray|Fill)|(secondary|tertiary|quaternary)SystemFill|(label|secondaryLabel|tertiaryLabel|quaternaryLabel|controlAccent|separator|link|textBackground|windowBackground|findHighlight|placeholderText|controlBackground|selectedContentBackground|underPageBackground|textColor|headerText|controlText)Color';
my $COLOUR = Lint::pattern("(^|[^A-Za-z0-9_])(NSColor)?\\.(${COLOUR_NAMES})([^A-Za-z0-9_]|\$)|NSColor\\.(white|black|red|green|blue|orange|yellow|gray|purple|brown|cyan|magenta|darkGray|lightGray)([^A-Za-z0-9_]|\$)|(NSColor|CGColor)[[:space:]]*\\([[:space:]]*(srgbRed|red|calibratedRed|deviceRed|displayP3Red|white|calibratedWhite|deviceWhite|genericGamma22White|hue|calibratedHue|deviceHue|gray|genericGrayGamma2_2Gray)[[:space:]]*:[[:space:]]*[0-9.]|(^|[^A-Za-z0-9_])Color\\.(red|orange|yellow|green|mint|teal|cyan|blue|indigo|purple|pink|brown|gray|white|black|primary|secondary|accentColor)([^A-Za-z0-9_]|\$)|(^|[^A-Za-z0-9_])Color[[:space:]]*\\([[:space:]]*(red|white|hue|\\.sRGB|\\.displayP3)|\\.(foregroundStyle|foregroundColor|tint|background|fill|stroke)[[:space:]]*\\([[:space:]]*\\.(red|orange|yellow|green|mint|teal|cyan|blue|indigo|purple|pink|brown|gray|white|black|accentColor)([^A-Za-z0-9_]|\$)");
my $FONT = Lint::pattern('ofSize:[[:space:]]*[0-9.]|pointSize:[[:space:]]*[0-9.]|\.system\([[:space:]]*size:[[:space:]]*[0-9.]|withSize\([[:space:]]*[0-9.]');
my $SYMBOL = Lint::pattern('(systemSymbolName|systemImage|systemName|symbolName)[[:space:]]*:[[:space:]]*"');
my $MATERIAL = Lint::pattern('NSVisualEffectView[[:space:]]*\\(|(^|[^A-Za-z0-9_])Material\\.|\\.(ultraThin|thin|regular|thick|ultraThick)Material([^A-Za-z0-9_]|$)');
my $TINT = Lint::pattern('(^|[^A-Za-z0-9_])tintColor[[:space:]]*=[^=]');
my $GLASS = Lint::pattern('NSGlassEffectView');

return {
    id => 'L29',
    bases => ['Sources/FabricUI', 'Sources/FabricAppRole'],
    wants => sub { my ($rel, $kind) = @_; return $kind eq 'swift' && $rel =~ m{^Sources/(?:FabricUI|FabricAppRole)/} },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        return ([]) if substr($rel, 0, length $DESIGN_FOLDER) eq $DESIGN_FOLDER;
        my $phase = $rel =~ m{^Sources/FabricUI/} ? 0 : 1;
        my @findings;
        push @findings, map { { phase => $phase, text => Lint::finding('L29', $rel, $_,
            'literal colour outside Sources/FabricUI/Design/; use a FabricColor role (DESIGN.md 2.6)') } } Lint::hits($file->nostr, $COLOUR);
        push @findings, map { { phase => $phase, text => Lint::finding('L29', $rel, $_,
            'literal font size outside Sources/FabricUI/Design/; use a FabricFont role (DESIGN.md 2.2)') } } Lint::hits($file->nostr, $FONT);
        push @findings, map { { phase => $phase, text => Lint::finding('L29', $rel, $_,
            'literal SF Symbol name outside Sources/FabricUI/Design/; use a FabricSymbol role (DESIGN.md 2.8)') } } Lint::hits($file->code, $SYMBOL);
        push @findings, map { { phase => $phase, text => Lint::finding('L29', $rel, $_,
            'NSVisualEffectView or SwiftUI Material outside Sources/FabricUI/Design/; the frost is drawn by ListWashView and glass is NSGlassEffectView (DESIGN.md 2.9.5)') } } Lint::hits($file->nostr, $MATERIAL);
        if (Lint::hits($file->nostr, $GLASS)) {
            push @findings, map { { phase => $phase, text => Lint::finding('L29', $rel, $_,
                'a tint set on glass; tint comes only from tintProminence and bezelColor on 2.9.2\'s controls (DESIGN.md 2.9.7 rule 5)') } } Lint::hits($file->nostr, $TINT);
        }
        return (\@findings);
    },
};
