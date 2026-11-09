# L41 Real devices in tests (ES 1.6.6, E5; docs/TESTING.md section 2 "Devices", section 3): a test never makes a sound,
# reads a microphone or camera, captures a screen or raises a permission prompt, on a server without speakers as on the
# Mac. Test code (Tests/, the test-support targets of Lint::SwiftText and the test host's FabricHostKit) builds every
# call engine with a test configuration (`.automated`, whose audio is the silent device), every window composition
# with silent alert sounds, and names no API that plays to the Mac's output or captures from its inputs, outside
# scripts/allow/L41.txt:
#
# - the shipping app's choices: `CallMediaConfiguration.app` or `configuration: .app`, `CallAudioDevices.system` or
#   `audio: .system`, `AppDevices.system` or `devices: .system`, `AppLaunchOptions.production.devices`, and
#   `SystemAlertSounds(` (or `.init(`, or with a trailing closure);
# - a media viewer on screen, whose player plays to the Mac's output: `MediaViewing(`, `AVMediaViewers(` or
#   `QuickLookPresenter(` with `.onScreen` among its arguments (none has a default presentation);
# - a WebRTC factory of its own, `RTCPeerConnectionFactory(` (`.init(` included), which plays and records through
#   WebRTC's default audio device module, the Mac's speakers and microphone; a test takes a test engine's;
# - sound output: `NSSound`, `NSBeep(`, `AVAudioPlayer`, `AVPlayer(`, `AVQueuePlayer`, `AVAudioEngine(`,
#   `AudioServicesPlaySystemSound`, `AudioServicesPlayAlertSound`, `AVSpeechSynthesizer`, `NSSpeechSynthesizer`;
# - capture and its prompts: `AVCaptureDevice`, `AVCaptureSession(`, `SCStream(`, `SCShareableContent`,
#   `SCScreenshotManager`, `SCContentSharingPicker`, `CGDisplayStream`, `CGRequestScreenCaptureAccess(`, and Fabric's
#   adapters over them, `SystemCaptureAccess(`, `SystemContentSharingPicker(`, `SystemCameras(`, `CameraCapture(`,
#   `ScreenShareCapturer(` (whose default stream is a real `SCStream`);
# - real notifications, whose sounds the system plays: `UNUserNotificationCenter`, `UserNotificationPresenter(`.
#
# The runtime half of the guard is `SystemDeviceGate`: whatever a test builds, outside the shipping app an engine for the
# Mac's devices refuses every call, `SystemAlertSounds` records the sound it refused instead of beeping, a media viewer
# shown on screen keeps its player paused, and a suite bundle's notifications carry no sound (`NotificationSounds`).
# Matched on the code view (comments gone, string
# contents blanked). Each finding's symbol is the function, initialiser or computed property it stands in, so an
# allowlist entry `path:function  # tag: reason` lifts the names of one function.
#
# Every allowlist entry's reason starts with a tag (Lint::Tags):
#
# - `witness:` the name is read only to prove the guard refuses it or to compare a choice, never to play or capture.
# - `stand-in:` the adapter is built over a recording stand-in (a capturer over a recording stream), never the device.
# - `approved:` a real device the product owner approved as an exception, listed in docs/TESTING.md section 2
#   "Devices": the reason names the decision as `product owner YYYY-MM-DD`, and the path lies in the opt-in code that
#   no default, affected or merge run starts (@OPT_IN), so an approval never lifts a name in a test that runs by
#   default. Opt-in code has no tag of its own: it opens a real device only under an approval.
package Lint::Rule::L41;

use strict;
use warnings;
use Lint::SwiftText;
use Lint::Tags;

# The tags of allowlist reasons (Lint::Tags); none takes a value.
my %TAGS = map { $_ => 1 } qw(witness stand-in approved);

# The opt-in code an `approved:` entry may name: the platform and gui automation and the GUI test driver, which only
# `scripts/test.sh platform --opt-in` and `gui --opt-in` start.
my @OPT_IN = ('Tests/Platform/', 'Tests/XCUI/', 'Sources/FabricTestDriver/');

# The citation an `approved:` reason carries: the product owner's decision and its date.
my $DECISION = qr/\bproduct owner \d{4}-\d{2}-\d{2}\b/a;

# The message tail every finding shares.
my $WHY = 'a test never makes a sound or opens a real device (docs/TESTING.md 2 "Devices")';

# The production target of the test host, scanned besides the test code of Lint::SwiftText.
my $HOST_KIT = 'Sources/FabricHostKit/';

# The fixes.
my $CONFIGURATION = 'the shipping app\'s choice opens the Mac\'s speakers, microphone, cameras and screens; a test takes the silent one (.automated, .silent, SilentAlertSounds)';
my $FACTORY = 'a WebRTC factory of its own plays and records through the Mac\'s speakers and microphone; take a test engine\'s factory';
my $SOUND = 'plays to the Mac\'s output device; inject a silent player and assert what it recorded';
my $CAPTURE = 'captures from a real camera, microphone or screen or asks for access; use the synthetic source or a recording stand-in';
my $NOTIFY = 'posts real notifications, whose sounds the system plays; use RecordingPresenter';
my $VIEWER = 'a media viewer on screen plays through the Mac\'s speakers and shows a window; pass .offscreen(SurfaceRecorder())';

# The names: pattern (its first group locates the finding and fills the `%s` of the name a finding gives it), the name,
# the fix, and optionally a pattern the second group (a call's balanced argument list) must match for a finding.
my @CHECKS = (
    [qr/(?<![A-Za-z0-9_])CallMediaConfiguration\s*\.\s*(app)(?![A-Za-z0-9_])/a, 'CallMediaConfiguration.%s', $CONFIGURATION],
    [qr/(?<![A-Za-z0-9_])(AppLaunchOptions)\s*\.\s*production\s*\.\s*devices(?![A-Za-z0-9_])/a, '%s.production.devices', $CONFIGURATION],
    [qr/(?<![A-Za-z0-9_])(MediaViewing|AVMediaViewers|QuickLookPresenter)\s*(\((?:[^()]++|(?2))*\))/a, '%s on screen', $VIEWER,
        qr/\.\s*onScreen(?![A-Za-z0-9_])/a],
    [qr/(?<![A-Za-z0-9_])(configuration)\s*:\s*\.\s*app(?![A-Za-z0-9_])/a, '%s: .app', $CONFIGURATION],
    [qr/(?<![A-Za-z0-9_])(CallAudioDevices|AppDevices)\s*\.\s*system(?![A-Za-z0-9_])/a, '%s.system', $CONFIGURATION],
    [qr/(?<![A-Za-z0-9_])(audio|devices)\s*:\s*\.\s*system(?![A-Za-z0-9_])/a, '%s: .system', $CONFIGURATION],
    [qr/(?<![A-Za-z0-9_])(SystemAlertSounds)\s*(?:\.\s*init\s*)?[({]/a, '%s', $CONFIGURATION],
    [qr/(?<![A-Za-z0-9_])(RTCPeerConnectionFactory)\s*(?:\.\s*init\s*)?\(/a, '%s', $FACTORY],
    [qr/(?<![A-Za-z0-9_])(NSSound|AVAudioPlayer|AVQueuePlayer|AVSpeechSynthesizer|NSSpeechSynthesizer)(?![A-Za-z0-9_])/a, '%s', $SOUND],
    [qr/(?<![A-Za-z0-9_])(NSBeep|AVPlayer|AVAudioEngine|AudioServicesPlaySystemSound|AudioServicesPlayAlertSound)\s*\(/a, '%s', $SOUND],
    [qr/(?<![A-Za-z0-9_])(AVCaptureDevice|SCShareableContent|SCScreenshotManager|SCContentSharingPicker|CGDisplayStream[A-Za-z]*)(?![A-Za-z0-9_])/a, '%s', $CAPTURE],
    [qr/(?<![A-Za-z0-9_])(AVCaptureSession|SCStream|CGRequestScreenCaptureAccess|SystemCaptureAccess|SystemContentSharingPicker|SystemCameras|CameraCapture|ScreenShareCapturer)\s*\(/a, '%s', $CAPTURE],
    [qr/(?<![A-Za-z0-9_])(UNUserNotificationCenter)(?![A-Za-z0-9_])/a, '%s', $NOTIFY],
    [qr/(?<![A-Za-z0-9_])(UserNotificationPresenter)\s*\(/a, '%s', $NOTIFY],
);

return {
    id => 'L41',
    bases => ['Tests'],
    lists => { allow => 1, debt => 0, folders => 0 },
    wants => sub {
        my ($rel, $kind) = @_;
        return $kind eq 'swift' && (Lint::SwiftText::is_test_code($rel) || substr($rel, 0, length $HOST_KIT) eq $HOST_KIT);
    },
    scan => sub {
        my ($file) = @_;
        my $rel = $file->rel;
        my $text = Lint::SwiftText::text($file);
        my $string = $text->{text};
        my @findings;
        for my $check (@CHECKS) {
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
        return [] if $changed && !$changed->{'scripts/allow/L41.txt'};
        return [Lint::Tags::check($context, 'L41', \%TAGS, sub {
            my ($entry, $word, $value, $add) = @_;
            return unless $word eq 'approved';
            my $path = $entry->{path};
            $add->($entry, "allowlist entry $entry->{key} is approved: without the decision; name it as `product owner YYYY-MM-DD` (docs/TESTING.md 2 \"Devices\")")
                unless $entry->{reason} =~ $DECISION;
            $add->($entry, "allowlist entry $entry->{key} is approved: outside the opt-in code (" . join(', ', @OPT_IN) . "); a test that runs by default never opens a real device (docs/TESTING.md 2 \"Devices\")")
                unless grep { substr($path, 0, length $_) eq $_ } @OPT_IN;
        })];
    },
};
