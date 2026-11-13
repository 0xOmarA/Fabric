# L41 Real devices in tests (ES 1.6.6, E5; docs/TESTING.md section 2 "Devices", section 3): a test never makes a sound,
# reads a microphone or camera, captures a screen or raises a permission prompt, on a server without speakers as on the
# Mac. Test code (Tests/, the test-support targets of Lint::SwiftText and the test host's FabricHostKit) builds every
# call engine with a test configuration (`.automated`, whose audio is the silent device), every window composition
# with silent alert sounds and capture stand-ins, and names no API that plays to the Mac's output or captures from its
# inputs, outside scripts/allow/L41.txt:
#
# - the shipping app's choices: `CallMediaConfiguration.app` or `configuration: .app`, `CallAudioDevices.system` or
#   `audio: .system`, `AppDevices.system` or `devices: .system`, `AppLaunchOptions.production.devices`,
#   `CaptureParts.system()` or `capture: .system()`, and `SystemAlertSounds(` (or `.init(`, or with a trailing closure);
# - a media viewer on screen, whose player plays to the Mac's output: `MediaViewing(`, `AVMediaViewers(` or
#   `QuickLookPresenter(` with `.onScreen` among its arguments (none has a default presentation);
# - a WebRTC factory of its own, `RTCPeerConnectionFactory(` (`.init(` included), which plays and records through
#   WebRTC's default audio device module, the Mac's speakers and microphone; a test takes a test engine's;
# - sound output: `NSSound`, `NSBeep(`, `AVAudioPlayer`, `AVPlayer(`, `AVQueuePlayer`, `AVAudioEngine(`,
#   `AudioServicesPlaySystemSound`, `AudioServicesPlayAlertSound`, `AVSpeechSynthesizer`, `NSSpeechSynthesizer`;
# - capture and its prompts: `AVCaptureDevice`, `AVCaptureSession(`, `SCStream(`, `SCShareableContent`,
#   `SCScreenshotManager`, `SCContentSharingPicker`, `CGDisplayStream`, `CGWindowListCreateImage(`,
#   `CGDisplayCreateImage(`, `CGRequestScreenCaptureAccess(`, `AXIsProcessTrustedWithOptions(` asked to prompt (`true`
#   among its arguments), and Fabric's adapters over them, `SystemCaptureAccess(`, `SystemContentSharingPicker(`,
#   `SharedContentSharingPicker(`, `SystemCameras(`, `SystemQRCodeCameras(`, `CameraCapture(`, `ScreenShareCapturer(`
#   (whose default stream is a real `SCStream`; each also with `.init(` or a trailing closure that names its
#   parameters), and the GUI test driver's own: `ScreenRecordingCheck.requestListing(`
#   and `AccessibilityTrustCheck.requestListing(` (the owner's one-time prompts), `ScreenCaptureKitSystem(` and the
#   real-system `WindowCapture.capture(windowNumber:path:deadline:)` (a call without `system:`);
# - real notifications, whose sounds the system plays, and System Settings: `UNUserNotificationCenter`,
#   `UserNotificationPresenter(`, `WorkspaceSettingsOpener(`.
#
# The scripts and the tests' tools capture nothing either (2026-11-13: a Screen Recording prompt naming the terminal
# stood open on the owner's screen for hours). The rule reads every Swift, shell, Python, C and Objective-C file of
# scripts/ (outside scripts/lint/ and scripts/allow/, which name these APIs on purpose), the Python of Tests/ (the
# peers among it) and the shell, C and Objective-C of Tests/ itself, without their comments, and finds the screen
# captures and the prompt there: `screencapture` run as a command (a quoted program name, a path ending in it, or a
# shell command),
# `SCShareableContent`, `SCScreenshotManager`, `SCStream(`, `CGWindowListCreateImage`, `CGDisplayCreateImage`,
# `CGDisplayStream`, `CGRequestScreenCaptureAccess`, `AVCaptureScreenInput`, and Python's `ImageGrab`, `pyautogui` and
# `mss`. Each finding's symbol is the Python function it lies in (the nearest `def` above it), or none. A capture that
# runs only after `CGPreflightScreenCaptureAccess` said yes, which never prompts, is listed with the tag `preflighted:`,
# accepted only in a file that reads the preflight itself or through `axdrive capturable`.
#
# In production code (Sources/ outside the test code above) every beep Fabric makes goes through its alert-sounds part
# (`InterfaceParts.sounds`, `AlertSounding`), which a test records: `NSBeep(`, `NSSound.beep(` and
# `AudioServicesPlay...Sound` appear only in the one allowlisted function, SystemAlertSounds' own output behind
# `SystemDeviceGate`.
#
# The runtime half of the guard is `SystemDeviceGate`: whatever a test builds, outside the shipping app an engine for the
# Mac's devices refuses every call, `SystemAlertSounds` records the sound it refused instead of beeping, the capture
# prompt, the system's screen picker and the verification camera refuse, a media viewer shown on screen keeps its
# player paused, and a suite bundle's notifications carry no sound (`NotificationSounds`). AppKit's own beeps are the
# beep guard's (FabricTestBeeps, docs/TESTING.md 2 "Devices").
# Matched on the code view (comments gone, string
# contents blanked). Each finding's symbol is the function, initialiser or computed property it stands in, so an
# allowlist entry `path:function  # tag: reason` lifts the names of one function.
#
# Every allowlist entry's reason starts with a tag (Lint::Tags):
#
# - `witness:` the name is read only to prove the guard refuses it or to compare a choice, never to play or capture.
# - `stand-in:` the adapter is built over a recording stand-in (a capturer over a recording stream), never the device.
# - `approved:` a real device the product owner approved as an exception, listed in docs/design/owner-decisions.md
#   "Approved real devices in tests": the reason names the decision as `product owner YYYY-MM-DD`, the path lies in
#   the opt-in code that no default run starts (@OPT_IN), so an approval never lifts a name in a test that runs by default,
#   and a line of that section names the entry's key in backticks with the same decision. Opt-in code has no tag of its
#   own: it opens a real device only under an approval.
# - `shipping:` production code's one beep, the shipping app's alert-sounds output; only for a path outside test code.
package Lint::Rule::L41;

use strict;
use warnings;
use File::Find ();
use Lint::SwiftText;
use Lint::Tags;
use Lint::Views;

# The tags of allowlist reasons (Lint::Tags); none takes a value.
my %TAGS = map { $_ => 1 } qw(witness stand-in approved shipping preflighted);

# The opt-in code an `approved:` entry may name: the platform and gui automation and the GUI test driver, which only
# `scripts/test.sh platform --opt-in` and `gui --opt-in` start.
my @OPT_IN = ('Tests/Platform/', 'Tests/XCUI/', 'Sources/FabricTestDriver/');

# The citation an `approved:` reason carries: the product owner's decision and its date.
my $DECISION = qr/\bproduct owner \d{4}-\d{2}-\d{2}\b/a;

# The document whose section "Approved real devices in tests" lists every approved exception, and that section's
# heading.
my $DECISIONS = 'docs/design/owner-decisions.md';
my $DEVICES = '## Approved real devices in tests';

# The message tail every finding shares.
my $WHY = 'a test never makes a sound or opens a real device';

# The production target of the test host, scanned besides the test code of Lint::SwiftText.
my $HOST_KIT = 'Sources/FabricHostKit/';

# The files the rule reads itself (the engine walks the Swift files of Sources/ and Tests/ and the Python of Tests/):
# by top folder, the kinds read, and the folders under it left out.
my %OWN_KINDS = (scripts => { map { $_ => 1 } qw(swift sh py m c) }, Tests => { map { $_ => 1 } qw(sh m c) });
my @OWN_SKIP = ('scripts/lint/', 'scripts/allow/');

# What makes a `preflighted:` entry's file safe: it reads the grant without a prompt first.
my $PREFLIGHT = qr/CGPreflightScreenCaptureAccess|\bcapturable\b/a;

# The fixes.
my $CONFIGURATION = 'the shipping app\'s choice opens the Mac\'s speakers, microphone, cameras and screens; a test takes the silent one (.automated, .silent, SilentAlertSounds)';
my $FACTORY = 'a WebRTC factory of its own plays and records through the Mac\'s speakers and microphone; take a test engine\'s factory';
my $SOUND = 'plays to the Mac\'s output device; inject a silent player and assert what it recorded';
my $CAPTURE = 'captures from a real camera, microphone or screen or asks for access; use the synthetic source or a recording stand-in';
my $NOTIFY = 'posts real notifications, whose sounds the system plays; use RecordingPresenter';
my $VIEWER = 'a media viewer on screen plays through the Mac\'s speakers and shows a window; pass .offscreen(SurfaceRecorder())';
my $PROMPT = 'raises a system permission prompt or drives the real screen; only the owner\'s setup command asks, and the driver\'s tests stand in for ScreenCaptureKit';
my $SETTINGS = 'opens System Settings on the Mac; pass a recording opener';
my $SCREEN = 'captures the screen or a window, which raises the Screen Recording prompt (naming the terminal) where this Mac has not granted it; capture only after CGPreflightScreenCaptureAccess said yes (axdrive capturable), which never prompts, and list it as preflighted:';
my $BEEP = 'beeps outside the alert-sounds part; every beep Fabric makes goes through InterfaceParts.sounds (AlertSounding), which a test records';

# The names: pattern (its first group locates the finding and fills the `%s` of the name a finding gives it), the name,
# the fix, and optionally a pattern the second group (a call's balanced argument list) must match for a finding.
my @CHECKS = (
    [qr/(?<![A-Za-z0-9_])CallMediaConfiguration\s*\.\s*(app)(?![A-Za-z0-9_])/a, 'CallMediaConfiguration.%s', $CONFIGURATION],
    [qr/(?<![A-Za-z0-9_])(AppLaunchOptions)\s*\.\s*production\s*\.\s*devices(?![A-Za-z0-9_])/a, '%s.production.devices', $CONFIGURATION],
    [qr/(?<![A-Za-z0-9_])(MediaViewing|AVMediaViewers|QuickLookPresenter)\s*(\((?:[^()]++|(?2))*\))/a, '%s on screen', $VIEWER,
        qr/\.\s*onScreen(?![A-Za-z0-9_])/a],
    [qr/(?<![A-Za-z0-9_])(configuration)\s*:\s*\.\s*app(?![A-Za-z0-9_])/a, '%s: .app', $CONFIGURATION],
    [qr/(?<![A-Za-z0-9_])(CallAudioDevices|AppDevices)\s*\.\s*system(?![A-Za-z0-9_])/a, '%s.system', $CONFIGURATION],
    [qr/(?<![A-Za-z0-9_])(CaptureParts)\s*\.\s*system\s*\(/a, '%s.system()', $CONFIGURATION],
    [qr/(?<![A-Za-z0-9_])(capture)\s*:\s*\.\s*system\s*\(/a, '%s: .system()', $CONFIGURATION],
    [qr/(?<![A-Za-z0-9_])(audio|devices)\s*:\s*\.\s*system(?![A-Za-z0-9_])/a, '%s: .system', $CONFIGURATION],
    [qr/(?<![A-Za-z0-9_])(SystemAlertSounds)\s*(?:\.\s*init\s*)?[({]/a, '%s', $CONFIGURATION],
    [qr/(?<![A-Za-z0-9_])(RTCPeerConnectionFactory)\s*(?:\.\s*init\s*)?\(/a, '%s', $FACTORY],
    [qr/(?<![A-Za-z0-9_])(NSSound|AVAudioPlayer|AVQueuePlayer|AVSpeechSynthesizer|NSSpeechSynthesizer)(?![A-Za-z0-9_])/a, '%s', $SOUND],
    [qr/(?<![A-Za-z0-9_])(NSBeep|AVPlayer|AVAudioEngine|AudioServicesPlaySystemSound|AudioServicesPlayAlertSound)\s*\(/a, '%s', $SOUND],
    [qr/(?<![A-Za-z0-9_])(AVCaptureDevice|SCShareableContent|SCScreenshotManager|SCContentSharingPicker|CGDisplayStream[A-Za-z]*)(?![A-Za-z0-9_])/a, '%s', $CAPTURE],
    [qr/(?<![A-Za-z0-9_])(AVCaptureSession|SCStream|CGRequestScreenCaptureAccess|CGWindowListCreateImage|CGDisplayCreateImage)\s*\(/a, '%s', $CAPTURE],
    [qr/(?<![A-Za-z0-9_])(SystemCaptureAccess|SystemContentSharingPicker|SharedContentSharingPicker|SystemCameras|SystemQRCodeCameras|CameraCapture|ScreenShareCapturer)\s*(?:\.\s*init\s*)?(?:\(|\{\s*(?:_|[a-z][A-Za-z0-9_]*)\s+in(?![A-Za-z0-9_]))/a, '%s', $CAPTURE],
    [qr/(?<![A-Za-z0-9_])(AXIsProcessTrustedWithOptions)\s*(\((?:[^()]++|(?2))*\))/a, '%s asked to prompt', $PROMPT,
        qr/(?<![A-Za-z0-9_])true(?![A-Za-z0-9_])/a],
    [qr/(?<![A-Za-z0-9_])(ScreenRecordingCheck|AccessibilityTrustCheck)\s*\.\s*requestListing\s*\(/a, '%s.requestListing()', $PROMPT],
    [qr/(?<![A-Za-z0-9_])(ScreenCaptureKitSystem)\s*(?:\.\s*init\s*)?\(/a, '%s', $PROMPT],
    [qr/(?<![A-Za-z0-9_])(WindowCapture)\s*\.\s*capture\s*(\((?:[^()]++|(?2))*\))/a, '%s.capture(windowNumber:path:deadline:)', $PROMPT,
        qr/\A(?![\s\S]*(?<![A-Za-z0-9_])system\s*:)/a],
    [qr/(?<![A-Za-z0-9_])(UNUserNotificationCenter)(?![A-Za-z0-9_])/a, '%s', $NOTIFY],
    [qr/(?<![A-Za-z0-9_])(UserNotificationPresenter)\s*\(/a, '%s', $NOTIFY],
    [qr/(?<![A-Za-z0-9_])(WorkspaceSettingsOpener)\s*\(/a, '%s', $SETTINGS],
);

# The screen captures and the prompt in scripts and the tests' tools: pattern (its first group names the finding).
my @SCRIPT_CHECKS = (
    [qr/(?:["'\/])(screencapture)(?=["'\s])/a, '%s'],
    [qr/(?<![A-Za-z0-9_])(SCShareableContent|SCScreenshotManager|CGWindowListCreateImage[A-Za-z]*|CGDisplayCreateImage[A-Za-z]*|CGDisplayStream[A-Za-z]*|CGRequestScreenCaptureAccess|AVCaptureScreenInput|ImageGrab|pyautogui|mss)(?![A-Za-z0-9_])/a, '%s'],
    [qr/(?<![A-Za-z0-9_])(SCStream)\s*\(/a, '%s'],
);

# The beeps production code makes only through the alert-sounds part.
my @PRODUCTION_CHECKS = (
    [qr/(?<![A-Za-z0-9_])(NSBeep|AudioServicesPlaySystemSound|AudioServicesPlayAlertSound)\s*\(/a, '%s', $BEEP],
    [qr/(?<![A-Za-z0-9_])(NSSound)\s*\.\s*beep\s*\(/a, '%s.beep()', $BEEP],
);

# script_findings($rel, $kind, \@lines): the screen captures of one script or tool file, as findings with the Python
# function each lies in.
sub script_findings {
    my ($rel, $kind, $lines) = @_;
    my $view = $kind eq 'sh' || $kind eq 'py' ? Lint::Views::python_lines($lines) : Lint::Views::code_lines($lines);
    my @findings;
    my @checks = @SCRIPT_CHECKS;
    # In a shell script the program runs bare at the start of a command.
    push @checks, [qr/(?:^|[;&|(]|\$\(|(?<![A-Za-z0-9_])(?:then|do|else|exec|sudo))\s*(screencapture)(?![A-Za-z0-9_\-.])/a, '%s']
        if $kind eq 'sh';
    for my $index (0 .. $#$view) {
        for my $check (@checks) {
            my ($pattern, $label) = @$check;
            while ($view->[$index] =~ /$pattern/g) {
                my $name = sprintf($label, $1);
                my $function;
                if ($kind eq 'py') {
                    for (my $up = $index; $up >= 0; $up--) {
                        if ($lines->[$up] =~ /^\s*(?:async\s+)?def\s+([A-Za-z_][A-Za-z0-9_]*)/a) { $function = $1; last }
                    }
                }
                my $where = defined $function ? " in $function" : '';
                push @findings, {
                    path => $rel, symbol => $function, line => $index + 1,
                    text => Lint::finding('L41', $rel, $index + 1, "$name$where: $SCREEN"),
                };
            }
        }
    }
    return @findings;
}

# own_files($root, $changed): the files the rule reads itself, as [rel, kind], sorted.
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
                return if grep { substr($rel, 0, length $_) eq $_ } @OWN_SKIP;
                return if $changed && !$changed->{$rel};
                push @files, [$rel, $kind];
            },
        }, "$root/$top");
    }
    return sort { $a->[0] cmp $b->[0] } @files;
}

# The test code the device checks apply to: Lint::SwiftText's test code and the test host's kit.
sub is_test_side {
    my ($rel) = @_;
    return Lint::SwiftText::is_test_code($rel) || substr($rel, 0, length $HOST_KIT) eq $HOST_KIT;
}

# devices_section($root): the lines of the owner decisions' section of approved real devices, or undef when the file
# is missing.
sub devices_section {
    my ($root) = @_;
    my $content = Lint::slurp("$root/$DECISIONS");
    return undef unless defined $content;
    my @lines;
    my $inside = 0;
    for my $line (split /\n/, $content) {
        if ($line =~ /^#{2,3} /) {
            $inside = $line eq $DEVICES;
            next;
        }
        push @lines, $line if $inside;
    }
    return \@lines;
}

return {
    id => 'L41',
    bases => ['Tests'],
    lists => { allow => 1, debt => 0, folders => 0 },
    wants => sub {
        my ($rel, $kind) = @_;
        return ($kind eq 'swift' && (is_test_side($rel) || $rel =~ m{^Sources/})) || ($kind eq 'py' && $rel =~ m{^Tests/});
    },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        if ($file->kind eq 'py') {
            my @found = script_findings($rel, 'py', $file->lines);
            delete $_->{line} for @found;
            return (\@found);
        }
        my $text = Lint::SwiftText::text($file);
        my $string = $text->{text};
        my @findings;
        for my $check (is_test_side($rel) ? @CHECKS : @PRODUCTION_CHECKS) {
            my ($pattern, $label, $message, $arguments) = @$check;
            while ($string =~ /$pattern/g) {
                my ($at, $name, $call) = ($-[1], sprintf($label, $1), $2);
                next if $arguments && $call !~ $arguments;
                my $function = Lint::SwiftText::function_before($string, $at);
                my $line = Lint::SwiftText::line_of($text, $at);
                push @findings, {
                    at => $at, path => $rel, symbol => $function,
                    text => Lint::finding('L41', $rel, $line, "$name in $function: $message; $WHY"),
                };
            }
        }
        @findings = sort { $a->{at} <=> $b->{at} } @findings;
        delete $_->{at} for @findings;
        return (\@findings);
    },
    finish => sub {
        my ($context) = @_;
        my $changed = $context->{changed};
        my @own;
        for my $file (own_files($context->{root}, $changed)) {
            my ($rel, $kind) = @$file;
            my $content = Lint::slurp("$context->{root}/$rel");
            if (!defined $content) {
                $context->{error}->("L41 cannot read $rel: $!");
                next;
            }
            my @lines = split /\n/, $content, -1;
            pop @lines if @lines && $lines[-1] eq '';
            push @own, script_findings($rel, $kind, \@lines);
        }
        delete $_->{line} for @own;
        return \@own if $changed && !$changed->{'scripts/allow/L41.txt'} && !$changed->{$DECISIONS};
        my $section;
        return [@own, Lint::Tags::check($context, 'L41', \%TAGS, sub {
            my ($entry, $word, $value, $add) = @_;
            my $path = $entry->{path};
            if ($word eq 'preflighted') {
                my $content = Lint::slurp("$context->{root}/$path") // '';
                $add->($entry, "allowlist entry $entry->{key} is preflighted: but $path never reads the grant first; check CGPreflightScreenCaptureAccess (or axdrive capturable) before the capture")
                    unless $content =~ $PREFLIGHT;
                return;
            }
            if ($word eq 'shipping') {
                $add->($entry, "allowlist entry $entry->{key} is shipping: in test code; only production code's one beep is shipping:")
                    if is_test_side($path) || $path !~ m{^Sources/};
                return;
            }
            return unless $word eq 'approved';
            my ($decision) = $entry->{reason} =~ /($DECISION)/;
            $add->($entry, "allowlist entry $entry->{key} is approved: without the decision; name it as `product owner YYYY-MM-DD`")
                unless defined $decision;
            $add->($entry, "allowlist entry $entry->{key} is approved: outside the opt-in code (" . join(', ', @OPT_IN) . "); a test that runs by default never opens a real device")
                unless grep { substr($path, 0, length $_) eq $_ } @OPT_IN;
            return unless defined $decision;
            $section //= devices_section($context->{root}) // [];
            my $key = "`$entry->{key}`";
            $add->($entry, "allowlist entry $entry->{key} is approved: but no line of $DECISIONS section \"Approved real devices in tests\" names $key with its decision ($decision); record the exception there")
                unless grep { index($_, $key) >= 0 && index($_, $decision) >= 0 } @$section;
        })];
    },
};
