# L33 Tool text (BB 1.7; agent access 5.3, 4.9, 20.1 as AA-L3; CR-W12-110): what the model reads about a tool is fixed
# text Fabric wrote, never built from data. In the tool files (Sources/FabricAgentAccess/Tools/ and the fixtures'
# Sources/FabricAgentAccessFixtures/), every `static let` or `static var` named `title` is typed `StaticString` and
# every one named `description` is typed `ToolDescription`, and each is initialised by one string literal with no
# interpolation (a computed or concatenated value is a finding); a description holds at most 1,200 characters.
package Lint::Rule::L33;

use strict;
use warnings;

my $LIMIT = 1200;
# A title or description declaration: its keyword, name, type and what follows the type.
my $DECLARATION = qr/static\s+(?:let|var)\s+(title|description)\s*:\s*([A-Za-z_][A-Za-z0-9_.]*)/a;
my %TYPE = (title => 'StaticString', description => 'ToolDescription');

# literal($text, $offset): the content of the one string literal that initialises a declaration whose type ends at
# `offset` (`= "..."` or `= """ ... """`, possibly on the next line), or undef when the initialiser is anything else.
sub literal {
    my ($text, $offset) = @_;
    pos($text) = $offset;
    return undef unless $text =~ /\G\s*=\s*/gc;
    if ($text =~ /\G"""\n(.*?)\n\s*"""/gcs) {
        my $content = $1;
        return undef unless $text =~ /\G[ \t]*(?:\n|\z)/gc;
        $content =~ s/^\s+//mg;
        $content =~ s/\\\n//g;
        $content =~ s/\n/ /g;
        return $content;
    }
    return undef unless $text =~ /\G"((?:[^"\\\n]|\\.)*)"/gc;
    my $content = $1;
    return undef unless $text =~ /\G[ \t]*(?:\n|\z)/gc;
    return $content;
}

return {
    id => 'L33',
    bases => ['Sources/FabricAgentAccess/Tools'],
    wants => sub {
        my ($rel, $kind) = @_;
        return $kind eq 'swift' && $rel =~ m{^Sources/(?:FabricAgentAccess/Tools|FabricAgentAccessFixtures)/};
    },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $full = Lint::SwiftText::full($file);
        my $text = join("\n", @$full);
        my @findings;
        while ($text =~ /$DECLARATION/g) {
            my ($name, $type, $end) = ($1, $2, pos($text));
            my $line = (substr($text, 0, $-[0]) =~ tr/\n//) + 1;
            my $add = sub { push @findings, { text => Lint::finding('L33', $rel, $line, "$_[0] (agent access 5.3, AA-L3)") } };
            if ($type ne $TYPE{$name}) {
                $add->("a tool's $name is a $TYPE{$name}, not $type");
                next;
            }
            my $content = literal($text, $end);
            if (!defined $content) {
                $add->("a tool's $name is one string literal Fabric wrote");
                pos($text) = $end;
                next;
            }
            pos($text) = $end;
            if ($content =~ /\\\(/) {
                $add->("a tool's $name has no interpolation");
                next;
            }
            if ($name eq 'description') {
                (my $plain = $content) =~ s/\\(.)/$1/g;
                my $length = length($plain);
                $add->("a tool's description holds at most $LIMIT characters (this one $length)") if $length > $LIMIT;
            }
        }
        return (\@findings);
    },
};
