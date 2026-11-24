# L45 Input and focus (the product owner's rule of 2026-11-09; docs/TESTING.md section 2 "UI", section 3): nothing a
# run starts posts input into the person's apps or takes their focus. The merge gate lints the whole tree on every
# change, so these hold wherever the code lies, also where no test the change selects would read it. Findings, with no
# allowlist but the one exception below (@EXCEPTIONS: the acceptance driver's real-pointer function):
#
# - a global input post, in every source of Sources/, Tests/ and scripts/: a CGEvent posted to an event tap
#   (`.post(tap:`, `CGEventTapPostEvent`, `.tapPostEvent(`), `CGEventPost(` or `CGEventPostToPSN(`, `.postToPSN(`, a
#   keyboard event built to be posted (`CGEvent(keyboardEventSource:`, `CGEventCreateKeyboardEvent`), a key posted
#   through Accessibility (`AXUIElementPostKeyboardEvent`, which types into whatever app has the focus), `IOHIDPostEvent`,
#   a pointer warp (`CGWarpMouseCursorPosition`, `CGDisplayMoveCursorToPoint`), an AppleScript keystroke, key press or
#   click (`keystroke "`, `keystroke (`, `keystroke return` and the other key constants, `key code <n>`, `key down` or
#   `key up` with a key, `click at {`), and the input tools `cliclick`, Python's `pyautogui` and `pynput`, with string
#   contents kept (an AppleScript handed to osascript is a string). Input lands in whatever app has the person's focus;
#   the test driver presses through Accessibility actions and posts its pointer gestures to the scratch bundle's
#   process alone (`CGEvent.postToPid`);
# - XCUI's clicks and keys (`.click()`, `.doubleClick()`, `.rightClick()`, `.hover()`, `.press(forDuration:`,
#   `.scroll(byDeltaX:`, `XCUICoordinate`, `.typeKey(`, `.typeText(`) in Swift code anywhere, and an XCUI launch or
#   activation (`.launch()`, `.activate()`) in Tests/XCUI/, outside the functions of a class of Tests/XCUI/ whose
#   `setUp` throws `XCTSkip` while `FABRIC_WINDOW_SCREEN` is `builtin` before anything in it launches: they are real
#   pointer and key events, and a launch activates the app, so the machine queue, which sets the request, never runs
#   them;
# - a LaunchServices open that brings the app forward: `"/usr/bin/open"` in Swift whose argument list (up to its first
#   `]`) lacks `"-g"`; a shell command that runs `open` without `-g`, at the start of a line or after `&&`, `||`, `;`,
#   `|`, `(`, `$(`, `then`, `do` or `else`; in Python, an argument list that starts with `"open"` or
#   `"/usr/bin/open"` and lacks a `-g` flag before its `]` or `)`, and a shell command string handed to `os.system` or
#   `subprocess` that starts with `open` without `-g`;
# - an open configuration that activates whatever the run asks, in test code (Tests/ and the test-support targets of
#   Lint::SwiftText) and the platform probe: `.activates = true`, and a `NSWorkspace.OpenConfiguration()` whose
#   function never sets `activates` after making it, since its default is true. They ask
#   `WindowScreenRequest.allowsActivation` or `ProbeFocus.mayActivate`.
#
# Comments never count: Swift, C and Objective-C are read without them, shell and Python without their comment lines.
# The engine walks the Swift files of Sources/ and Tests/ and the Python files of Tests/; this rule reads the other
# kinds (shell, C, Objective-C, AppleScript, Python of Sources/, everything of scripts/, scripts/research/ included)
# itself. Only Fixtures/ folders, whose lint fixtures hold these patterns on purpose, are not read; there is no
# allowlist, only the one exception of @EXCEPTIONS.
package Lint::Rule::L45;

use strict;
use warnings;
use File::Find ();
use Lint::SwiftText;
use Lint::Views;

# The message tail every finding shares.
my $WHY = 'nothing a run starts posts input into the person\'s apps or takes their focus';

# Global input posts: pattern, name.
# The key names AppleScript's `keystroke`, `key down` and `key up` take without quotes.
my $APPLESCRIPT_KEY = qr/(?:return|tab|space|enter|linefeed|quote|command|shift|option|control)(?![A-Za-z0-9_])/a;

my @POSTS = (
    [qr/\.post\(\s*tap:|(?<![A-Za-z0-9_])CGEventTapPostEvent(?![A-Za-z0-9_])|\.tapPostEvent\(/a, 'an event posted to a tap'],
    [qr/(?<![A-Za-z0-9_])CGEventPost(?:ToPSN)?\s*\(/a, 'CGEventPost'],
    [qr/\.postToPSN\(/a, 'postToPSN'],
    [qr/CGEvent\(\s*keyboardEventSource:|(?<![A-Za-z0-9_])CGEventCreateKeyboardEvent(?![A-Za-z0-9_])/a, 'a keyboard event'],
    [qr/(?<![A-Za-z0-9_])AXUIElementPostKeyboardEvent(?![A-Za-z0-9_])/a, 'a keyboard event posted through Accessibility'],
    [qr/(?<![A-Za-z0-9_])IOHIDPostEvent(?![A-Za-z0-9_])/a, 'a HID event'],
    [qr/(?<![A-Za-z0-9_])(?:CGWarpMouseCursorPosition|CGDisplayMoveCursorToPoint)(?![A-Za-z0-9_])/a, 'a pointer warp'],
    [qr/(?<![A-Za-z0-9_])keystroke\s+(?:"|\(|$APPLESCRIPT_KEY)|(?<![A-Za-z0-9_])key code\s+[0-9]|(?<![A-Za-z0-9_])key (?:down|up)\s+(?:"|\{|$APPLESCRIPT_KEY)|(?<![A-Za-z0-9_])click at\s*\{/a,
        'an AppleScript keystroke or click'],
    [qr/(?<![A-Za-z0-9_])(?:cliclick|pyautogui|pynput)(?![A-Za-z0-9_])/a, 'an input tool'],
);

# XCUI's input: pattern, name.
my @XCUI_INPUT = (
    [qr/\.(?:click|doubleClick|rightClick|hover)\(\)|\.press\(forDuration:|\.scroll\(byDeltaX:|(?<![A-Za-z0-9_])XCUICoordinate(?![A-Za-z0-9_])/a,
        'an XCUI pointer event'],
    [qr/\.typeKey\(|\.typeText\(/a, 'an XCUI key event'],
);

# An XCUI launch or activation, which takes the person's focus.
my $XCUI_LAUNCH = qr/\.(?:launch|activate)\(\s*\)/a;

# The skip as the XCUI classes write it (the bundle imports no Fabric module, so it reads the variable itself): on the
# code view, where string contents are blanks, and on the view with strings kept, which names the variable and value.
my $SKIP_CODE = qr/environment\[" *"\]\?\.lowercased\(\)\s*==\s*" *"\s*\{\s*throw\s+XCTSkip\(/a;
my $SKIP_FULL = qr/\Aenvironment\["FABRIC_WINDOW_SCREEN"\]\?\.lowercased\(\)\s*==\s*"builtin"\s*\{\s*throw\s+XCTSkip\(/a;

# A type or extension and its name.
my $TYPE = qr/(?<![A-Za-z0-9_.@])(?:enum|struct|class|actor|extension)\s+([A-Za-z_][A-Za-z0-9_.]*)/a;
# Names after `class` that declare no type (`class func`, `class var`).
my %NOT_A_TYPE = map { $_ => 1 } qw(func var let subscript override final static);

# A shell command that runs `open`: at the start of a line or of a command after `&&`, `||`, `;`, `|`, `(`, `$(`,
# `then`, `do` or `else` (after `run`, `exec` or `command`), or anywhere with a flag.
my $SHELL_OPEN = qr{(?:^|&&|\|\||[;|(]|(?<![A-Za-z0-9_])(?:then|do|else)(?![A-Za-z0-9_]))\s*(?:run\s+|exec\s+|command\s+)?(?:/usr/bin/)?open\s|(?:^|[\s;&|(])(?:/usr/bin/)?open\s+-[A-Za-z]}a;
my $SHELL_BACKGROUND = qr/\s-[A-Za-z]*g/a;

# A Python argument list that runs `open` (its arguments up to `]` or `)` in group 1), and a shell command string handed
# to `os.system` or `subprocess` that does (its text up to the closing quote in group 1).
my $PYTHON_OPEN_LIST = qr{[\[(]\s*["'](?:/usr/bin/)?open["']\s*,([^\])]*)}a;
my $PYTHON_OPEN_COMMAND = qr{(?:system|run|call|Popen|check_call|check_output|getoutput|getstatusoutput)\(\s*f?["']((?:/usr/bin/)?open\s[^"']*)}a;
my $PYTHON_BACKGROUND = qr{["']-[A-Za-z]*g}a;

# The kinds this rule reads itself, by folder: everything but the engine's Swift of Sources/ and Tests/ and Python of
# Tests/.
my %OWN_KINDS = (Sources => { map { $_ => 1 } qw(sh m c applescript scpt py) }, Tests => { map { $_ => 1 } qw(sh m c applescript scpt) },
    scripts => { map { $_ => 1 } qw(swift sh py m c applescript scpt) });

# joined(\@lines): the lines as one string and the offset each starts at.
sub joined {
    my ($lines) = @_;
    my (@starts, $offset);
    $offset = 0;
    for my $line (@$lines) {
        push @starts, $offset;
        $offset += length($line) + 1;
    }
    return { text => join("\n", @$lines), starts => \@starts };
}

# posts($rel, $view): the global input posts of a joined view, as [line, order, message].
sub posts {
    my ($view) = @_;
    my @found;
    for my $post (@POSTS) {
        my ($pattern, $name) = @$post;
        while ($view->{text} =~ /$pattern/g) {
            push @found, [Lint::SwiftText::line_of($view, $-[0]), $-[0],
                "$name posts input to the window server, where it lands in whatever app has the person's focus; press "
                    . "through Accessibility actions or post to the scratch bundle's own process (CGEvent.postToPid)"];
        }
    }
    return @found;
}

# innermost($types, $at): the innermost type or extension holding an offset, as its last name component, or undef.
sub innermost {
    my ($types, $at) = @_;
    my $best;
    for my $type (@$types) {
        next unless $type->{open} < $at && $at < $type->{close};
        $best = $type if !$best || $type->{open} > $best->{open};
    }
    return $best ? (split /\./, $best->{name})[-1] : undef;
}

# skipping($code, $full, $types): the names of the types whose `setUp` skips under the request before it launches.
sub skipping {
    my ($code, $full, $types) = @_;
    my $string = $code->{text};
    my %names;
    while ($string =~ /(?<![A-Za-z0-9_])func\s+setUp(?![A-Za-z0-9_])/ag) {
        my $after = pos($string);
        my $open = Lint::SwiftText::body_open($string, $after);
        next unless defined $open;
        my $close = Lint::SwiftText::matching($string, $open);
        my $body = substr($string, $open, $close - $open);
        next unless $body =~ $SKIP_CODE;
        my $skip = $open + $-[0];
        my $line = Lint::SwiftText::line_of($code, $skip);
        my $column = $skip - $code->{starts}[$line - 1];
        next unless substr($full->{text}, $full->{starts}[$line - 1] + $column) =~ $SKIP_FULL;
        next if substr($string, $open, $skip - $open) =~ $XCUI_LAUNCH;
        my $type = innermost($types, $skip);
        $names{$type} = 1 if defined $type;
        pos($string) = $after;
    }
    return \%names;
}

# swift($rel, $file): the findings of a Swift file.
sub swift {
    my ($rel, $file) = @_;
    my $code = Lint::SwiftText::text($file);
    my $full = joined(Lint::SwiftText::full($file));
    my $string = $code->{text};
    my @found = posts($full);

    my $xcui = substr($rel, 0, length 'Tests/XCUI/') eq 'Tests/XCUI/';
    my @checks = map { [@$_, 'input'] } @XCUI_INPUT;
    push @checks, [$XCUI_LAUNCH, 'an XCUI launch or activation', 'launch'] if $xcui;
    if (grep { $string =~ $_->[0] } @checks) {
        my @types;
        while ($string =~ /$TYPE/g) {
            my ($name, $after) = ($1, pos($string));
            next if $NOT_A_TYPE{$name};
            my $open = Lint::SwiftText::body_open($string, $after);
            next unless defined $open;
            push @types, { name => $name, open => $open, close => Lint::SwiftText::matching($string, $open) };
            pos($string) = $after;
        }
        my $skipping = $xcui ? skipping($code, $full, \@types) : {};
        for my $check (@checks) {
            my ($pattern, $name, $kind) = @$check;
            while ($string =~ /$pattern/g) {
                my $at = $-[0];
                my $function = Lint::SwiftText::function_before($string, $at);
                my $type = innermost(\@types, $at);
                next if defined $type && $skipping->{$type} && $function ne '-' && $function ne 'init';
                my $what = $kind eq 'input'
                    ? 'is a real pointer or key event, which lands in the frontmost app; keep XCUI input in a class of Tests/XCUI whose setUp '
                        . 'throws XCTSkip under FABRIC_WINDOW_SCREEN=builtin before it launches anything'
                    : 'activates the app, which takes the person\'s focus, in a class whose setUp does not throw XCTSkip under '
                        . 'FABRIC_WINDOW_SCREEN=builtin before it launches anything';
                push @found, [Lint::SwiftText::line_of($code, $at), $at, "$name in $function $what"];
            }
        }
    }

    while ($full->{text} =~ m{"/usr/bin/open"}g) {
        my $at = $-[0];
        my $rest = substr($full->{text}, $+[0]);
        my $end = index($rest, ']');
        my $arguments = $end < 0 ? $rest : substr($rest, 0, $end);
        next if index($arguments, '"-g"') >= 0;
        push @found, [Lint::SwiftText::line_of($full, $at), $at,
            '/usr/bin/open without "-g" brings the app it opens forward, which takes the person\'s focus; pass "-g"'];
    }

    if (Lint::SwiftText::is_test_code($rel) || $rel =~ m{^Sources/FabricPlatformProbe/}) {
        while ($string =~ /\.activates\s*=\s*true(?![A-Za-z0-9_])/ag) {
            my $at = $-[0];
            my $function = Lint::SwiftText::function_before($string, $at);
            push @found, [Lint::SwiftText::line_of($code, $at), $at,
                "activates = true in $function brings the app it opens forward whatever the run asks; set it from "
                    . 'WindowScreenRequest.allowsActivation or ProbeFocus.mayActivate'];
        }
        while ($string =~ /(?<![A-Za-z0-9_])OpenConfiguration\(\s*\)/ag) {
            my ($at, $after) = ($-[0], $+[0]);
            my $close = enclosing_close($string, $at);
            next if substr($string, $after, $close - $after) =~ /\.activates\s*=/a;
            my $function = Lint::SwiftText::function_before($string, $at);
            push @found, [Lint::SwiftText::line_of($code, $at), $at,
                "an OpenConfiguration in $function never sets activates, whose default brings the app it opens forward; set it "
                    . 'from WindowScreenRequest.allowsActivation or ProbeFocus.mayActivate'];
        }
    }
    return @found;
}

# enclosing_close($string, $offset): the offset of the `}` that closes the innermost function, initialiser or computed
# property body holding an offset (as Lint::SwiftText::function_before finds it), or the string's length at file level.
sub enclosing_close {
    my ($string, $offset) = @_;
    my $close = length $string;
    my $head = substr($string, 0, $offset);
    while ($head =~ /(?<![A-Za-z0-9_.])(?:func\s+[A-Za-z_][A-Za-z0-9_]*|(?:init|deinit|subscript)\b|var\s+[A-Za-z_][A-Za-z0-9_]*\s*:[^={\n]*(?=\{))/gas) {
        my $open = Lint::SwiftText::body_open($string, pos($head));
        next unless defined $open && $open < $offset;
        my $end = Lint::SwiftText::matching($string, $open);
        $close = $end if $end > $offset;
    }
    return $close;
}

# other($rel, $kind, \@lines): the findings of a shell, Python, C, Objective-C or AppleScript file.
sub other {
    my ($rel, $kind, $lines) = @_;
    my $view = $kind eq 'sh' || $kind eq 'py' ? Lint::Views::python_lines($lines)
        : $kind eq 'm' || $kind eq 'c' ? Lint::Views::code_lines($lines)
        : $lines;
    my @found = posts(joined($view));
    if ($kind eq 'sh') {
        for my $index (0 .. $#$view) {
            my $line = $view->[$index];
            next unless $line =~ $SHELL_OPEN && $line !~ $SHELL_BACKGROUND;
            push @found, [$index + 1, 0, 'open without -g brings the app it opens forward, which takes the person\'s focus; pass -g'];
        }
    }
    if ($kind eq 'py') {
        my $text = joined($view);
        for my $pattern ([$PYTHON_OPEN_LIST, $PYTHON_BACKGROUND], [$PYTHON_OPEN_COMMAND, $SHELL_BACKGROUND]) {
            my ($opens, $background) = @$pattern;
            while ($text->{text} =~ /$opens/g) {
                my ($at, $arguments) = ($-[0], $1);
                next if $arguments =~ $background;
                push @found, [Lint::SwiftText::line_of($text, $at), $at,
                    'open without -g brings the app it opens forward, which takes the person\'s focus; pass -g'];
            }
        }
    }
    return @found;
}

# own_files($root, $changed): the files this rule reads itself, as [rel, kind], sorted.
sub own_files {
    my ($root, $changed) = @_;
    my @files;
    for my $top (sort keys %OWN_KINDS) {
        next unless -d "$root/$top";
        my $kinds = $OWN_KINDS{$top};
        File::Find::find({
            no_chdir => 1,
            preprocess => sub { return grep { $_ ne 'Fixtures' && $_ ne '__pycache__' } @_ },
            wanted => sub {
                my $path = $File::Find::name;
                return unless -f $path && $path =~ /\.([A-Za-z]+)\z/a && $kinds->{$1};
                my ($kind, $rel) = ($1, substr($path, length($root) + 1));
                return if $changed && !$changed->{$rel};
                push @files, [$rel, $kind];
            },
        }, "$root/$top");
    }
    return sort { $a->[0] cmp $b->[0] } @files;
}

# The one exception (the lead's decision of 2026-11-24 on the owner's lift of 2026-11-21, while he travels): the
# acceptance driver's function that moves the real pointer and clicks or scrolls with it, for a row whose copy is in
# front. Only that function, in only that file, and only while it checks all three conditions before its first warp or
# post: the runner was started with --may-come-forward, the marker that the owner is away exists, and the window in
# front under the point is the copy's own. A list that grows past this one entry, or a function that loses a check, fails
# FabricToolingTests (LintInputFocusRuleTests); a function that loses a check also loses the exception here.
our @EXCEPTIONS = (['scripts/acceptance/axdrive.swift', 'realPointerAct']);

# The checks the excepted function makes before it moves anything, as they read in its code.
our @EXCEPTION_CHECKS = (
    ['guard mayComeForward', 'the runner was started with --may-come-forward'],
    ['/.build/owner-away', 'the marker that the owner is away exists'],
    ['kCGWindowOwnerPID', 'the window in front under the point is the copy\'s'],
);

# excepted($rel, $lines, $found): the findings of $found that do not lie in an excepted function of $rel, and a finding
# for each check an excepted function lacks before its first warp or post (it then keeps its findings).
sub excepted {
    my ($rel, $lines, $found) = @_;
    my @kept = @$found;
    for my $exception (@EXCEPTIONS) {
        my ($file, $symbol) = @$exception;
        next unless $rel eq $file;
        my ($start) = grep { $lines->[$_] =~ /^func \Q$symbol\E\(/ } 0 .. $#$lines;
        next unless defined $start;
        my ($end) = grep { $lines->[$_] =~ /^\}/ } $start + 1 .. $#$lines;
        next unless defined $end;
        my ($first) = grep { $lines->[$_] =~ /CGWarpMouseCursorPosition|\.post\(tap:/ } $start .. $end;
        my $before = join "\n", @{$lines}[$start .. (defined $first ? $first : $end)];
        my @missing = grep { index($before, $_->[0]) < 0 } @EXCEPTION_CHECKS;
        if (@missing) {
            push @kept, [$start + 1, 1, "the real-pointer function $symbol, L45's one exception, does not check that "
                . join(', ', map { $_->[1] } @missing) . " before it moves anything, so it is no exception"];
            next;
        }
        @kept = grep { $_->[0] < $start + 1 || $_->[0] > $end + 1 } @kept;
    }
    return @kept;
}

return {
    id => 'L45',
    bases => ['Sources', 'Tests'],
    wants => sub {
        my ($rel, $kind) = @_;
        return $kind eq 'swift' || $kind eq 'py';
    },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my @found = $file->kind eq 'swift' ? swift($rel, $file) : other($rel, 'py', $file->lines);
        return ([], @found ? { rel => $rel, found => \@found } : undef);
    },
    finish => sub {
        my ($context) = @_;
        my %by_path;
        for my $fact (@{ $context->{facts} }) {
            my $value = $fact->[2];
            $by_path{ $value->{rel} } = $value->{found};
        }
        for my $own (own_files($context->{root}, $context->{changed})) {
            my ($rel, $kind) = @$own;
            my $content = Lint::slurp("$context->{root}/$rel");
            if (!defined $content) {
                $context->{error}->("L45 cannot read $rel: $!");
                next;
            }
            my @lines = split /\n/, $content, -1;
            pop @lines if @lines && $lines[-1] eq '';
            my @found = $kind eq 'swift'
                ? swift($rel, Lint::File->new(rel => $rel, kind => 'swift', lines => \@lines))
                : other($rel, $kind, \@lines);
            @found = excepted($rel, \@lines, \@found);
            $by_path{$rel} = \@found if @found;
        }
        my @findings;
        for my $rel (sort keys %by_path) {
            for my $found (sort { $a->[0] <=> $b->[0] || $a->[1] <=> $b->[1] } @{ $by_path{$rel} }) {
                push @findings, { text => Lint::finding('L45', $rel, $found->[0], "$found->[2]; $WHY") };
            }
        }
        return \@findings;
    },
};
