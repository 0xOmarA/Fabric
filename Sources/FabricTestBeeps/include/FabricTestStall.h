// The stall stack dump of every test process: when no test has ended for the stall bound, the process writes its main
// thread's stack, every thread's stack with its run state, and the tests it started and has not ended into its own log,
// so a hang names its cause, and the thread it waits for, without any tool that attaches to the process (each attach
// raises the Developer Tools prompt on the owner's Mac).
//
// Part of FabricTestBeeps, the C test support linked into every test bundle (through FabricTestScratchTesting, which
// Package.swift's everyTestSupport gives every test target), it installs itself as the bundle loads, before any test
// runs: it notes the main thread, installs a SIGUSR2 handler and starts a thread of its own that runs
// `fabric_test_stall_watch`. FabricTestScratchTesting defines that (`StallWatch`): it follows the process's event
// stream and, when no test ends for the bound, writes a header, asks for the main thread's stack
// (`fabric_test_stall_dump`), reads every thread's (`fabric_test_stall_dump_threads`) and lists the tests started and
// not ended after them.
//
// The handler runs on the signalled thread and captures its frames with `backtrace`, then notifies the waiting
// caller with `write`. The caller resolves symbols and writes the report. Nothing here is linked into the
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

#include <stdbool.h>
#include <stdint.h>

/// Follows the process's test events and dumps the stacks of a stall; called once, on a thread of its own, as the
/// bundle loads. FabricTestScratchTesting defines it; the weak default, used when nothing else does, returns at once.
void fabric_test_stall_watch(void);

/// Reports an unfinished test run at exit and returns whether it interrupted a run. FabricTestScratchTesting defines it.
bool fabric_test_report_unfinished_run(void);

/// Registers the calling thread for `fabric_test_stall_dump` and returns its number, or -1 when every place is taken.
/// The main thread is number 0, registered as the bundle loads (or, when the bundle loads on another thread, once the
/// main queue first runs).
int fabric_test_stall_register_current_thread(void);

/// Captures registered thread `thread`'s stack in its signal handler, writes the frames and the load addresses
/// of images with missing symbols to `descriptor`, and returns 1 once
/// it is written, 0 when it is not written within `timeoutMilliseconds` (the thread never ran the handler, say with the
/// signal blocked), and -1 when no thread has that number or the dump is not installed. One dump runs at a time.
/// Registering a thread unblocks SIGUSR2 on it.
int fabric_test_stall_dump(int thread, int descriptor, int timeoutMilliseconds);

/// Writes to `descriptor` every thread of the process but the caller: its identifier, name, run state and share of a
/// processor (a thread that spins reads running, near 100 percent; one blocked in a wait reads waiting), then its stack.
/// The caller reads each thread itself: it suspends the thread only while it reads the thread's registers and walks its
/// frame records with `vm_read_overwrite`, and names the frames once every thread runs again, so a thread that blocks
/// SIGUSR2 (a worker of the cooperative pool) is shown too and none is stopped while a lock is taken. Returns how many
/// threads it showed, or -1 when the threads could not be listed. Nothing attaches to the process.
int fabric_test_stall_dump_threads(int descriptor);

/// How many threads the last `fabric_test_stall_dump_threads` found running or ready to run, -1 before any.
int fabric_test_stall_last_running_threads(void);

/// The processor time the process used so far, user and system, in microseconds (`getrusage`).
uint64_t fabric_test_process_processor_microseconds(void);

/// The machine's load average over the last minute (`getloadavg`), or -1 when it cannot be read.
double fabric_test_machine_load(void);

/// The machine's logical processors (`hw.logicalcpu`), or 0 when it cannot be read.
int fabric_test_machine_processors(void);

/// The machine's runnable threads (running or ready to run) by scheduler priority, read from every process this user
/// may read (`proc_pidinfo`, which attaches to nothing): `bands` counts priorities 0 to 4 (the background tier), 5 to
/// 19, 20 to 30, 31 to 36 and 37 up; `read` processes were read of the `processes` that exist.
typedef struct {
    int bands[5];
    int read;
    int processes;
} FabricRunnableThreads;

/// The machine's runnable threads by scheduler priority now (`FabricRunnableThreads`).
FabricRunnableThreads fabric_test_machine_runnable_threads(void);

/// How many threads of the process's own child processes (the servers and tools a test starts and waits on) are running
/// or ready to run now (`proc_pidinfo`, which attaches to nothing), 0 when there are none or none can be read: a test
/// process parked on a child the machine starves is starved, not parked.
int fabric_test_children_running_threads(void);

/// 1 once the process's font warm-up finished, 0 before.
int fabric_test_fonts_warmed(void);

/// 1 once the main queue's wait for the font warm-up saw it finish, 0 before.
int fabric_test_fonts_gated(void);

#endif
