// The window guard of every test process (2026-11-13: test windows' menus and panels stood on the owner's external
// display while the test windows themselves showed on the built-in one): when the run asks for the built-in display
// (FABRIC_WINDOW_SCREEN=builtin) and another display is attached, a window the process orders on screen or moves while
// visible, whose AppKit frame touches another display, and a menu about to pop up on another display, are reported,
// with the window's class, level and frame, or the menu's point.
//
// Part of FabricTestBeeps, the C test support linked into every test bundle, it installs itself as the bundle loads, in a
// process that has AppKit: it replaces NSWindow's ordering and frame calls (`orderWindow:relativeTo:`, which
// `orderFront:` and `makeKeyAndOrderFront:` go through, `orderFrontRegardless`, `setFrame:display:` and with `animate:`)
// and NSMenu's pop-ups (`popUpMenuPositioningItem:atLocation:inView:`, `popUpContextMenu:withEvent:forView:`) by
// versions that call AppKit's own first and then check, the menu before it tracks, and once a second it sweeps every
// window of the process on the main run loop, for what reaches the screen without those calls (the text input bubble
// of 2026-11-13 did). Visible means ordered in, as AppKit's own `isVisible` answers: a test's stand-in that overrides
// `isVisible` to say it shows, and never reaches the window server, is not reported. It reads AppKit's frame, not the window server's: the machine
// queue's injected stopgap library moves only the window server's copy of a top-level window, so a window whose AppKit
// frame lies on the external display shows on the built-in one while its menus, popovers, tooltips and child windows,
// which AppKit places from that frame, open on the external one. Each report goes to `fabric_test_window_off_screen`,
// which FabricTestScratchTesting defines to fail the test whose call ordered the window (`TestWindows`). With
// FABRIC_WINDOW_GUARD_STATS set, the process writes the checks it made and their total time to standard error as it
// exits: the guard's cost.
#ifndef FABRIC_TEST_WINDOWS_H
#define FABRIC_TEST_WINDOWS_H

#include <stdbool.h>
#include <CoreGraphics/CGGeometry.h>

#if defined(__OBJC__)
#import <Foundation/Foundation.h>
/// Hears each window or menu the guard found off the display the run asks for, described. FabricTestScratchTesting
/// defines it; the guard's own weak definition, used when nothing else does, keeps the count in
/// `fabric_test_windows_reported`.
void fabric_test_window_off_screen(NSString *_Nonnull window);

/// The guard's decision: the frames among `screens` (each an NSRect in AppKit's global coordinates) other than the one
/// at index `target` that `rect` touches, as text, or nil when it touches none of them. The guard calls it with the
/// attached screens and the built-in one as the target; its own tests call it with screens of their own.
NSString *_Nullable fabric_test_windows_touched(CGRect rect, NSArray<NSValue *> *_Nonnull screens, unsigned long target);

/// The placement's decision, `WindowScreenPlacement`'s rule in a test process: `rect` itself when it touches no display
/// among `screens` other than the one at `target`; else, when it lies mostly on another display, carried into the
/// target's visible frame at the same fraction of the free room (`WindowScreenPlacement.moved`), and when it lies
/// mostly on the target, pulled inside the target's visible frame (`pulledInside`), shrunk only to fit.
CGRect fabric_test_windows_placed(CGRect rect, NSArray<NSValue *> *_Nonnull screens, NSArray<NSValue *> *_Nonnull visibleFrames,
                                  unsigned long target);

/// Makes the guard and the placement judge by these stand-in displays (frames and visible frames in AppKit's global
/// coordinates, `target` the index of the one windows belong on) instead of the attached ones, whatever the run asks
/// for; nil frames go back to the attached displays. For the placement's own tests, in a process where no other test
/// shows windows: it is one setting for the whole process.
/// The step the hooks run first as a window is ordered in, and on a sheet's host as the sheet begins: `window` takes its
/// placed frame now when it lies elsewhere (`fabric_test_windows_placed`), shown or not. For the placement's own tests,
/// which never show a window.
void fabric_test_windows_place_for_showing(id _Nonnull window);

void fabric_test_windows_stand_in(NSArray<NSValue *> *_Nullable frames, NSArray<NSValue *> *_Nullable visibleFrames, unsigned long target);
#endif

/// How many times the placement gave a window another frame than it was about to take.
long fabric_test_windows_placed_count(void);

/// Whether the guard replaced NSWindow's ordering calls and NSMenu's pop-up in this process.
bool fabric_test_windows_watching(void);

/// How many windows and menus the guard checked so far, and the nanoseconds the checks took (the guard's cost).
long fabric_test_windows_checks(void);
long fabric_test_windows_check_nanoseconds(void);

/// How many windows and menus the guard reported so far.
long fabric_test_windows_reported(void);

#endif
