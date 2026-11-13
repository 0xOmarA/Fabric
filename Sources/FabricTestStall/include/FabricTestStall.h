// The stall stack dump of every test process: when no test has ended for the stall bound, the process writes its main
// thread's stack and the tests it started and has not ended into its own log, so a hang names its cause without any
// tool that attaches to the process (each attach raises the Developer Tools prompt on the owner's Mac).
//
// Linked into every test bundle (through FabricTestScratchTesting, which Package.swift's everyTestSupport gives every
// test target), it installs itself as the bundle loads, before any test runs: it notes the main thread, installs a
// SIGUSR2 handler and starts a thread of its own that runs `fabric_test_stall_watch`. FabricTestScratchTesting defines
// that (`StallWatch`): it follows the process's event stream and, when no test ends for the bound, writes a header,
// asks for the main thread's stack (`fabric_test_stall_dump`) and lists the tests started and not ended after it.
//
// The handler runs on the signalled thread and calls only async-signal-safe functions: `backtrace` and
// `backtrace_symbols_fd`, which walk the thread's frames and print them (symbols through `dladdr`) to the descriptor
// without allocating, and `write`, which tells the waiting caller the stack is written. Nothing here is linked into the
// app: the manifest keeps every test-support target out of the bundled executable's closure (G4).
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
int fabric_test_stall_dump(int thread, int descriptor, int timeoutMilliseconds);

#endif
