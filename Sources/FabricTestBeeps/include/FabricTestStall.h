// The stall stack dump of every test process: when no test has ended for the stall bound, the process writes its main
// thread's stack and the tests it started and has not ended into its own log, so a hang names its cause without any
// tool that attaches to the process (each attach raises the Developer Tools prompt on the owner's Mac).
//
// Part of FabricTestBeeps, the C test support linked into every test bundle (through FabricTestScratchTesting, which
// Package.swift's everyTestSupport gives every test target), it installs itself as the bundle loads, before any test
// runs: it notes the main thread, installs a SIGUSR2 handler and starts a thread of its own that runs
// `fabric_test_stall_watch`. FabricTestScratchTesting defines that (`StallWatch`): it follows the process's event
// stream and, when no test ends for the bound, writes a header, asks for the main thread's stack
// (`fabric_test_stall_dump`) and lists the tests started and not ended after it.
//
// The handler runs on the signalled thread and calls only async-signal-safe functions: `backtrace` and
// `backtrace_symbols_fd`, which walk the thread's frames and print them (symbols through `dladdr`) to the descriptor
// without allocating, and `write`, which tells the waiting caller the stack is written. Nothing here is linked into the
// app: the manifest keeps every test-support target out of the bundled executable's closure (G4).
//
// It also makes the process's first font requests one at a time, before any main-actor test. When the first Core Text
// font requests of a fresh process come from several threads at once, a thread can block forever in libFontRegistry's
// synchronous request to `fontd` (FabricTextLayout's `FontRegistryWarmUp` records it). That warm-up runs on Fabric's
// first layout only, and AppKit's own font requests (a text field, a label made by a main-actor test) never pass
// through it. So as the bundle loads, a thread of its own makes the system font and typesets the maths sample
// `FontRegistryWarmUp` typesets, and a block queued on the main queue, which runs before any main-actor work the tests
// enqueue, waits for it. When the warm-up does not finish within FABRIC_FONT_WARMUP_SECONDS (60 unless set), the
// process writes "test process: the font server did not answer the process's first font request in N s" and the
// requesting thread's stack, and exits with status 70, rather than leaving every main-actor test unfinished.
#ifndef FABRIC_TEST_STALL_H
#define FABRIC_TEST_STALL_H

/// Follows the process's test events and dumps the stacks of a stall; called once, on a thread of its own, as the
/// bundle loads. FabricTestScratchTesting defines it; the weak default, used when nothing else does, returns at once.
void fabric_test_stall_watch(void);

/// Registers the calling thread for `fabric_test_stall_dump` and returns its number, or -1 when every place is taken.
/// The main thread is number 0, registered as the bundle loads (or, when the bundle loads on another thread, once the
/// main queue first runs).
int fabric_test_stall_register_current_thread(void);

/// Has registered thread `thread` write its own stack to descriptor `descriptor`, one frame a line, and returns 1 once
/// it is written, 0 when it is not written within `timeoutMilliseconds` (the thread never ran the handler, say with the
/// signal blocked), and -1 when no thread has that number or the dump is not installed. One dump runs at a time.
/// Registering a thread unblocks SIGUSR2 on it.
int fabric_test_stall_dump(int thread, int descriptor, int timeoutMilliseconds);

/// Writes to `descriptor`, once each, the images that hold frames of the last stack written whose symbols `dladdr`
/// cannot name (a stripped image, such as SwiftPM's testing helper), with their load addresses, so
/// `atos -o <image> -l <address> <frame addresses>` names them later without attaching to anything.
void fabric_test_stall_write_images(int descriptor);

/// 1 once the process's font warm-up finished, 0 before.
int fabric_test_fonts_warmed(void);

/// 1 once the main queue's wait for the font warm-up saw it finish, 0 before.
int fabric_test_fonts_gated(void);

#endif
