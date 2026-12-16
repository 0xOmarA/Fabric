# Helpers of the lint rules L20, L21 and L22 (BB 1.7; docs/TESTING.md section 3) that read a Swift file as one text
# instead of line by line: a trait, a task group or a loop spans lines, and a finding names the declaration it
# belongs to. Every helper works on the code view of Lint::Views::split_lines (comments removed, the contents of
# every string literal blanked, multi-line, raw and interpolated ones included, the code of an interpolation kept),
# joined with newlines, so a brace, a keyword or a name inside a comment or a string never counts.
package Lint::SwiftText;

use strict;
use warnings;

# The source targets that hold test-support code besides Tests/: the test-support libraries of Package.swift and
# the test driver. FabricBench (the report-only benchmarks), FabricHost (the test host, whose control lines a report
# reads) and FabricPlatformProbe (the opt-in platform probe) are executables of their own, not code a gating test
# runs in its process. FabricHostKit, the library FabricHost is built from, keeps the host's treatment: it is the
# host's production-shaped composition (its `footprint` line is what report suites read), and the gating rules apply
# to the tests that compose it in process (FabricHostTests, the system suites' rig).
our @TEST_SUPPORT_TARGETS = qw(FabricTestScratch FabricTestScratchTesting FabricTestViews FabricTestHarness FabricTestDoubles
    FabricTestTime FabricTestStore FabricTestServer FabricMCPTesting FabricTestDriver FabricTestChannel FabricTestSearchQuality);
my %TEST_SUPPORT = map { $_ => 1 } @TEST_SUPPORT_TARGETS;

# is_test_code($rel): whether a repository-relative Swift path is test code: anything under Tests/, or a file of a
# test-support target.
sub is_test_code {
    my ($rel) = @_;
    return 1 if $rel =~ m{^Tests/};
    return $rel =~ m{^Sources/([^/]+)/} && $TEST_SUPPORT{$1} ? 1 : 0;
}

# code($file): the file's code lines with comments removed and string contents blanked (see above).
sub code {
    my ($file) = @_;
    return $file->l16->{code};
}

# full($file): the file's code lines with comments removed and string literals kept, for the patterns that name an
# environment variable or a tool, which code names in strings.
sub full {
    my ($file) = @_;
    return $file->l16->{full};
}

# text($file): the file's code view as one string and the offset at which each line starts, as
# { text, starts => [offset of line 1, ...] }, built once per file.
sub text {
    my ($file) = @_;
    return $file->{swift_text} //= do {
        my $lines = code($file);
        my @starts;
        my $offset = 0;
        for my $line (@$lines) {
            push @starts, $offset;
            $offset += length($line) + 1;
        }
        { text => join("\n", @$lines), starts => \@starts };
    };
}

# line_of($text, $offset): the 1-based line of an offset of the joined text.
sub line_of {
    my ($text, $offset) = @_;
    my $starts = $text->{starts};
    my ($low, $high) = (0, $#$starts);
    while ($low < $high) {
        my $middle = int(($low + $high + 1) / 2);
        if ($starts->[$middle] <= $offset) { $low = $middle } else { $high = $middle - 1 }
    }
    return $low + 1;
}

# matching($string, $open): the offset of the bracket that closes the one at offset `open` (`{`, `(` or `[`), or the
# string's length when the file ends first. Brackets of the other kinds nest inside and are skipped as a whole.
sub matching {
    my ($string, $open) = @_;
    my %close = ('{' => '}', '(' => ')', '[' => ']');
    my @stack = ($close{ substr($string, $open, 1) });
    pos($string) = $open + 1;
    while ($string =~ /\G[^{}()\[\]]*([{}()\[\]])/gc) {
        my $bracket = $1;
        if (exists $close{$bracket}) {
            push @stack, $close{$bracket};
        } elsif ($bracket eq $stack[-1]) {
            pop @stack;
            return pos($string) - 1 unless @stack;
        }
    }
    return length $string;
}

# The keywords that open a declaration a trait or a statement belongs to, and the name that follows them.
my $DECLARATION = qr/(?<![A-Za-z0-9_.])(func|init|struct|class|enum|actor|extension|protocol|var|let|case)\b\s*([A-Za-z_][A-Za-z0-9_.]*)?/a;

# declaration_after($string, $offset): the name of the first declaration at or after an offset, which is the test
# function or suite type an attribute's trait applies to (`@Test(.timeLimit(...)) func name`), `init` for an
# initialiser, or `-` when the file declares nothing after it.
sub declaration_after {
    my ($string, $offset) = @_;
    pos($string) = $offset;
    return '-' unless $string =~ /\G.*?$DECLARATION/gcs;
    return $1 eq 'init' ? 'init' : ($2 // $1);
}

# function_before($string, $offset): the name of the innermost function, initialiser, deinitialiser, subscript or
# computed property whose body holds an offset, which names the code a statement sits in, or `-` when no such body
# holds it (file level, a type's stored-property initialiser such as `static let x = { ... }()` or a `lazy var`, an
# observed stored property). Only a body that encloses the offset counts: a statement after the end of a function is
# never credited to it, so an allowlist entry naming one function lifts nothing placed after it.
sub function_before {
    my ($string, $offset) = @_;
    my $name = '-';
    my $head = substr($string, 0, $offset);
    while ($head =~ /(?<![A-Za-z0-9_.])(?:func\s+([A-Za-z_][A-Za-z0-9_]*)|(init|deinit|subscript)\b|var\s+([A-Za-z_][A-Za-z0-9_]*)\s*:[^={\n]*(?=\{))/gas) {
        my $candidate = $1 // $2 // $3;
        my $open = body_open($string, pos($head));
        next unless defined $open && $open < $offset;
        $name = $candidate if matching($string, $open) > $offset;
    }
    return $name;
}

# A keyword that starts another declaration, which ends the search for a body.
my $NEXT_DECLARATION = qr/^(?:func|init|deinit|subscript|var|let|struct|class|enum|actor|extension|protocol|case|typealias|associatedtype)$/a;

# body_open($string, $offset): the offset of the `{` that opens the body of the declaration whose head ends at an
# offset, skipping its parameter list, generic clause and other bracketed parts whole, or undef when the declaration
# has no body (a protocol requirement): the enclosing scope closes, or another declaration starts, first.
sub body_open {
    my ($string, $offset) = @_;
    my $at = $offset;
    while ($at < length $string) {
        my $char = substr($string, $at, 1);
        return $at if $char eq '{';
        return undef if $char eq '}' || $char eq ')' || $char eq ']';
        if ($char eq '(' || $char eq '[') {
            $at = matching($string, $at) + 1;
        } elsif ($char =~ /[A-Za-z_]/a) {
            pos($string) = $at;
            $string =~ /\G([A-Za-z_][A-Za-z0-9_]*)/gca;
            my $word = $1;
            return undef if $word =~ $NEXT_DECLARATION;
            $at += length $word;
        } else {
            $at++;
        }
    }
    return undef;
}


1;
