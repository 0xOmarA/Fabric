# L16 Temporary folders (BB 1.7, CR-W0-11): test code takes its folders from FabricTestScratch, never from the
# system temporary folder: no temporary-folder APIs, no /tmp, /var/tmp or /var/folders paths, no TMPDIR reads, no
# shell mktemp without a template of its own, and no shell TMPDIR expansions outside scripts/tmpdir-allowlist.txt.
# Python counterparts under Tests may not name the system temporary paths either.
package Lint::Rule::L16;

use strict;
use warnings;

# Source targets that hold test code besides Tests/ (test support, harness, bench, host, test driver, probe), in the
# order their findings print.
my @TEST_CODE_TARGETS = qw(FabricTestScratch FabricTestScratchTesting FabricTestViews FabricTestHarness FabricTestDoubles FabricTestTime FabricTestStore FabricTestServer FabricTestSearchQuality FabricBench FabricHost FabricHostKit FabricTestDriver FabricTestChannel FabricPlatformProbe);
my %TARGET_PHASE = map { $TEST_CODE_TARGETS[$_] => $_ + 1 } 0 .. $#TEST_CODE_TARGETS;
my $PYTHON_PHASE = 100;

# The message of every L16 finding.
my $MESSAGE = 'system temporary folder in test code; take folders from FabricTestScratch (withScratchDirectory, .scratchDirectory) (BB 1.7)';
# APIs that name or create files in the system temporary folder, matched in code outside string literals.
my $API = '(^|[^A-Za-z0-9_])(temporaryDirectory|NSTemporaryDirectory|itemReplacementDirectory|mkdtemps?|mkstemps?|mkostemps?|tmpfile|tmpnam|tempnam|confstr)([^A-Za-z0-9_]|$)';
# Paths of the system temporary folders (/tmp, /var/tmp, the per-user /var/folders/.../T and their /private forms)
# wherever they stand in a string literal: a path of its own, a shell command, a multi-line script.
my $PATH = '(^|[^A-Za-z0-9_.~-])((/private)?(/var)?/tmp|(/private)?/var/folders)([^A-Za-z0-9_.-]|$)';
# The name of the per-user temporary folder (getconf, confstr), in code or strings.
my $DARWIN = 'DARWIN_USER_TEMP_DIR';
# Reading TMPDIR in Swift, which is the system temporary folder whenever tests run outside scripts/test.sh:
# `getenv("TMPDIR")`, a subscript `["TMPDIR"]` that is not assigned to, one with a default
# (`environment["TMPDIR", default: ...]`) and a key compared with "TMPDIR" (`.first { $0.key == "TMPDIR" }`,
# `!=`, `~=`, `case "TMPDIR"`). Setting it for a child, `environment["TMPDIR"] = folder`, `"TMPDIR": folder`,
# `.merging(["TMPDIR": folder])` or `updateValue(folder, forKey: "TMPDIR")`, is how children are kept in a
# scratch folder and stays allowed.
my $TMPDIR = 'getenv\([[:space:]]*"TMPDIR"|\[[[:space:]]*"TMPDIR"[[:space:]]*\]([[:space:]]*$|[[:space:]]*([^=[:space:]]|==))|\[[[:space:]]*"TMPDIR"[[:space:]]*,[[:space:]]*default[[:space:]]*:|(==|!=|~=)[[:space:]]*"TMPDIR"|"TMPDIR"[[:space:]]*(==|!=|~=)|(^|[^A-Za-z0-9_])case[[:space:]]+"TMPDIR"';
# A shell `mktemp` inside a string literal that puts its file in TMPDIR: no template after its options (up to the
# end of the string or the command: `;`, `|`, `&`, `)`, a backtick, a redirection), or `-t` / `--tmpdir`, which
# name a prefix inside TMPDIR. A template of its own (`mktemp -d "$WORK/x.XXXXXX"`, `mktemp -d \(folder)/x.XXXXXX`)
# is fine. Strings on one line read as one command line, so `["/usr/bin/mktemp", "-d", path]` keeps its template.
my $MKTEMP_BARE = '(^|[^A-Za-z0-9_.-])mktemp([[:space:]]+(-[A-Za-su-z]+|--[a-z-]+=[^[:space:]]*|--[a-su-z][a-z-]*))*[[:space:]]*($|[;|&)`<>]|[0-9]+[<>])';
my $MKTEMP_PREFIX = '(^|[^A-Za-z0-9_.-])mktemp([[:space:]]+-[^[:space:]]*)*[[:space:]]+(-[A-Za-z]*t|--tmpdir([[:space:]]|$))';
# A shell expansion of TMPDIR inside a string literal (`$TMPDIR`, `${TMPDIR}`, `${TMPDIR:-...}`), which a script run
# by /bin/sh -c or written out as a stand-in uses as the folder for its files. A file whose stand-ins read TMPDIR
# because the test checks the TMPDIR a tool hands its children is listed in scripts/tmpdir-allowlist.txt.
my $SHELL_TMPDIR = '\$\{?TMPDIR([^A-Za-z0-9_]|$)';
# The message of an L16 finding for a shell TMPDIR expansion, which the allowlist can lift.
my $SHELL_MESSAGE = 'TMPDIR expansion in a string of test code; give the child a folder from FabricTestScratch, or list a test of the TMPDIR a tool hands its children in scripts/tmpdir-allowlist.txt (BB 1.7)';

# The checks of a Swift file in the order they print: a pattern and the view it reads.
my @SWIFT_CHECKS = (
    [Lint::pattern($API), 'code'],
    [Lint::pattern("$PATH|$DARWIN"), 'strings'],
    [Lint::pattern($DARWIN), 'code'],
    [Lint::pattern($TMPDIR), 'full'],
    [Lint::pattern("$MKTEMP_BARE|$MKTEMP_PREFIX"), 'strings'],
);
my $SHELL = Lint::pattern($SHELL_TMPDIR);
my $PYTHON = Lint::pattern("$PATH|$DARWIN");

# The phase a file's findings print in: Tests first, then the test-code targets in their order, then Python files.
sub phase_of {
    my ($rel, $kind) = @_;
    return $PYTHON_PHASE if $kind eq 'py';
    return 0 if $rel =~ m{^Tests/};
    my ($target) = $rel =~ m{^Sources/([^/]+)/};
    return defined $target ? $TARGET_PHASE{$target} : undef;
}

return {
    id => 'L16',
    bases => ['Tests'],
    wants => sub {
        my ($rel, $kind) = @_;
        return $kind eq 'py' || ($kind eq 'swift' && defined phase_of($rel, $kind));
    },
    prepare => sub { Lint::path_list('tmpdir-allowlist.txt') },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my @findings;
        if ($file->kind eq 'py') {
            push @findings, map { { phase => $PYTHON_PHASE, key => $file->walk, text => Lint::finding('L16', $rel, $_, $MESSAGE) } }
                Lint::hits($file->python, $PYTHON);
            return (\@findings);
        }
        my $phase = phase_of($rel, 'swift');
        my $views = $file->l16;
        for my $check (@SWIFT_CHECKS) {
            push @findings, map { { phase => $phase, text => Lint::finding('L16', $rel, $_, $MESSAGE) } }
                Lint::hits($views->{ $check->[1] }, $check->[0]);
        }
        if (!Lint::Lists::in_path_list(Lint::path_list('tmpdir-allowlist.txt'), $rel)) {
            push @findings, map { { phase => $phase, text => Lint::finding('L16', $rel, $_, $SHELL_MESSAGE) } }
                Lint::hits($views->{strings}, $SHELL);
        }
        return (\@findings);
    },
};
