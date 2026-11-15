// The AppKit beep guard of every test process (docs/TESTING.md section 2 "Devices"; product owner 2026-11-09): no
// test makes a sound, and a test whose action makes AppKit beep fails, naming the beep.
//
// Linked into every test bundle (Package.swift's everyTestSupport), the guard installs itself as the bundle loads,
// before any test runs, in a process that has AppKit. The three ends of the responder chain where AppKit beeps at a
// key, a command or text nobody handled (`-[NSResponder noResponderFor:]` for keyDown:, `doCommandBySelector:` and
// `insertText:` with no next responder) record the beep instead of playing it. Every other beep AppKit makes itself
// (`NSBeep()` inside the text system, a control, a menu or a window's key handling) is silent, its alert type set to
// none, and heard all the same: `NSBeep()` logs "Beep!" to AppKit's Sound category whatever its alert type, on the
// beeping thread before it returns, and the guard's log hook (`os_log_set_hook`, debug level) records each one, named
// by the function `NSBeep()` returns to (the method that beeped, or the caller of one that ends in the beep). The hook
// compares one word of each debug-level line with AppKit's beep format; it finds which word holds a line's format by
// logging a line of its own as it installs, and listens only once it found it (`fabric_test_beeps_listening`). Each beep recorded goes to `fabric_test_appkit_beep`, which
// FabricTestScratchTesting defines to fail the test that made it unless the test expected it (`AppKitBeeps.expecting`).
// Nothing here depends on the machine queue's injected stopgap library, so a test beeps nowhere on a server without one.
#ifndef FABRIC_TEST_BEEPS_H
#define FABRIC_TEST_BEEPS_H

#include <stdbool.h>

#if defined(__OBJC__)
@class NSString;
/// Hears each AppKit beep the guard recorded, named ("a keyDown: nobody handled at NSWindow", "NSBeep() from
/// -[NSTextField textShouldEndEditing:]"). FabricTestScratchTesting
/// defines it; the guard's own weak definition, used when nothing else does, keeps the beep in `fabric_test_beeps_heard`.
void fabric_test_appkit_beep(NSString *_Nonnull beep);
#endif

/// Whether the guard replaced the responder chain's three beeping ends in this process.
bool fabric_test_beeps_guarding(void);

/// Whether AppKit's own other beeps are silent in this process (its alert type is none).
bool fabric_test_beeps_silent(void);

/// Whether the guard hears every `NSBeep()` of this process through AppKit's sound log.
bool fabric_test_beeps_listening(void);

/// How many beeps the guard recorded in this process so far.
long fabric_test_beeps_heard(void);

// The stall stack dump and the font warm-up every test process installs as its bundle loads.
#include "FabricTestStall.h"

// The window guard every test process installs as its bundle loads.
#include "FabricTestWindows.h"

// The main thread's user-initiated class, in the frontmost application's role, every test process takes as its bundle loads.
#include "FabricTestMainThread.h"

#endif
