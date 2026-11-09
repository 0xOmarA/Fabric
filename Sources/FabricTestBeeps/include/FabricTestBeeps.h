// The AppKit beep guard of every test process (docs/TESTING.md section 2 "Devices"; product owner 2026-11-09): no
// test makes a sound, and a test whose action makes AppKit beep fails, naming the beep.
//
// Linked into every test bundle (Package.swift's everyTestSupport), the guard installs itself as the bundle loads,
// before any test runs, in a process that has AppKit: the three ends of the responder chain where AppKit beeps at a
// key, a command or text nobody handled (`-[NSResponder noResponderFor:]` for keyDown:, `doCommandBySelector:` and
// `insertText:` with no next responder) record the beep instead of playing it, and every other beep AppKit makes
// itself (`NSBeep()` inside the text system, a control or a menu) is silent, its alert type set to none. Each beep
// recorded goes to `fabric_test_appkit_beep`, which FabricTestScratchTesting defines to fail the test that made it
// unless the test expected it (`AppKitBeeps.expecting`). Nothing here depends on the machine queue's injected stopgap
// library, so a test beeps nowhere on a server without one.
#ifndef FABRIC_TEST_BEEPS_H
#define FABRIC_TEST_BEEPS_H

#include <stdbool.h>

#if defined(__OBJC__)
@class NSString;
/// Hears each AppKit beep the guard recorded, named ("unhandled keyDown: at NSWindow"). FabricTestScratchTesting
/// defines it; the guard's own weak definition, used when nothing else does, keeps the beep in `fabric_test_beeps_heard`.
void fabric_test_appkit_beep(NSString *_Nonnull beep);
#endif

/// Whether the guard replaced the responder chain's three beeping ends in this process.
bool fabric_test_beeps_guarding(void);

/// Whether AppKit's own other beeps are silent in this process (its alert type is none).
bool fabric_test_beeps_silent(void);

/// How many beeps the guard recorded in this process so far.
long fabric_test_beeps_heard(void);

#endif
