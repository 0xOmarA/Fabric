// The stall stack dump (see the header).
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <libproc.h>
#include <mach/mach.h>
#include <poll.h>
#include <pthread.h>
#if __has_include(<ptrauth.h>)
#include <ptrauth.h>
#endif
#include <signal.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sysexits.h>
#include <sys/resource.h>
#include <sys/sysctl.h>
#include <unistd.h>
#include "FabricTestStall.h"

/// How many threads can be registered, the main thread's place among them, and how many frames a stack shows.
enum { FabricStallThreads = 16, FabricStallFrames = 128 };

/// The registered threads, each published by its `ready` flag; place 0 is the main thread's.
static pthread_t threads[FabricStallThreads];
static atomic_bool ready[FabricStallThreads];
/// The next place `fabric_test_stall_register_current_thread` hands out.
static atomic_int nextPlace = 1;
/// The state of a stack capture when it has no target or the handler already claimed it.
enum { CaptureIdle = -1, CaptureInProgress = -2 };
/// The requested thread's place, or one of the capture states.
static atomic_int capture = CaptureIdle;
/// The pipe the handler writes one byte to once it captured the stack; both ends non-blocking and closed on exec.
static int written[2] = {-1, -1};
/// Whether the handler and the pipe are installed.
static atomic_bool installed = false;
/// One dump at a time.
static pthread_mutex_t dumping = PTHREAD_MUTEX_INITIALIZER;
/// The frames captured by the handler and published by its store to lastFrameCount.
static void *lastFrames[FabricStallFrames];
static atomic_int lastFrameCount = 0;

/// The default watch, used when FabricTestScratchTesting is not linked: nothing to follow.
__attribute__((weak)) void fabric_test_stall_watch(void) {
}

/// The default exit check when FabricTestScratchTesting is not linked.
__attribute__((weak)) bool fabric_test_report_unfinished_run(void) {
    return false;
}

/// Makes an unfinished run fail even if Swift's main executor returned through exit(0).
static void checkTestRunAtExit(void) {
    if (fabric_test_report_unfinished_run()) {
        _exit(EX_SOFTWARE);
    }
}

/// Captures the signalled thread's frames and wakes the caller, with async-signal-safe calls only.
static void writeStack(int signal) {
    (void)signal;
    int saved = errno;
    int place = atomic_load(&capture);
    if (place >= 0 && pthread_equal(threads[place], pthread_self())
        && atomic_compare_exchange_strong(&capture, &place, CaptureInProgress)) {
        atomic_store(&lastFrameCount, backtrace(lastFrames, FabricStallFrames));
        char done = 1;
        while (write(written[1], &done, 1) == -1 && errno == EINTR) {
        }
    }
    errno = saved;
}

/// Publishes the calling thread at `place`, with SIGUSR2 unblocked on it: a thread started from a thread that blocks it
/// (a worker of the cooperative pool blocks most signals, and a new thread inherits the mask) would otherwise never
/// run the handler.
static void notePlace(int place) {
    sigset_t usr2;
    sigemptyset(&usr2);
    sigaddset(&usr2, SIGUSR2);
    pthread_sigmask(SIG_UNBLOCK, &usr2, NULL);
    threads[place] = pthread_self();
    atomic_store(&ready[place], true);
}

/// Notes the main thread, from the main queue.
static void noteMain(void *unused) {
    (void)unused;
    notePlace(0);
}

/// The watch thread's body.
static void *runWatch(void *unused) {
    (void)unused;
    fabric_test_stall_watch();
    return NULL;
}

int fabric_test_stall_register_current_thread(void) {
    int place = atomic_fetch_add(&nextPlace, 1);
    if (place >= FabricStallThreads) {
        return -1;
    }
    notePlace(place);
    return place;
}

/// Names the images of frames whose symbols are unavailable so the log can be symbolicated later.
static void writeImages(int descriptor, int count) {
    const void *bases[FabricStallFrames];
    int known = 0;
    for (int index = 0; index < count; index++) {
        Dl_info info;
        if (dladdr(lastFrames[index], &info) == 0 || info.dli_sname != NULL || info.dli_fname == NULL) {
            continue;
        }
        bool listed = false;
        for (int seen = 0; seen < known; seen++) {
            listed = listed || bases[seen] == info.dli_fbase;
        }
        if (!listed) {
            bases[known++] = info.dli_fbase;
            dprintf(descriptor, "test process stall: image %s loaded at %p (atos -o <image> -l <address> names its frames)\n",
                info.dli_fname, info.dli_fbase);
        }
    }
}

/// Formats frames away from the signal handler and writes each symbol or its raw address.
static void writeFrames(int descriptor, void *const *frames, int count) {
    char **symbols = backtrace_symbols(frames, count);
    for (int index = 0; index < count; index++) {
        if (symbols != NULL) {
            dprintf(descriptor, "%s\n", symbols[index]);
        } else {
            dprintf(descriptor, "%d   %p\n", index, frames[index]);
        }
    }
    free(symbols);
}

/// How many threads `fabric_test_stall_dump_threads` shows, and how many frames of each.
enum { FabricStallThreadsShown = 512, FabricStallWalkFrames = 64 };

/// One thread as the walk read it.
typedef struct {
    uint64_t identifier;
    integer_t runState;
    integer_t cpuUsage;
    bool isMain;
    bool walked;
    int frameCount;
    void *frames[FabricStallWalkFrames];
    char name[64];
} StallThread;

/// The threads of the last walk; only the watch fills it, one dump at a time.
static StallThread walkedThreads[FabricStallThreadsShown];
/// How many threads of the last walk were running or ready to run.
static atomic_int lastRunningThreads = -1;

int fabric_test_stall_last_running_threads(void) {
    return atomic_load(&lastRunningThreads);
}

/// `address` without a pointer signature.
static uintptr_t stripped(uintptr_t address) {
#if __has_feature(ptrauth_calls)
    return (uintptr_t)ptrauth_strip((void *)address, ptrauth_key_return_address);
#else
    return address;
#endif
}

/// Reads the registers of suspended `thread` and walks its frame records, reading each with `vm_read_overwrite`, which
/// fails instead of faulting on a bad address; the frames, innermost first.
static int walkStack(thread_t thread, void **frames, int capacity) {
#if defined(__arm64__)
    arm_thread_state64_t state;
    mach_msg_type_number_t count = ARM_THREAD_STATE64_COUNT;
    if (thread_get_state(thread, ARM_THREAD_STATE64, (thread_state_t)&state, &count) != KERN_SUCCESS) {
        return 0;
    }
    uintptr_t pc = stripped((uintptr_t)arm_thread_state64_get_pc(state));
    uintptr_t lr = stripped((uintptr_t)arm_thread_state64_get_lr(state));
    uintptr_t fp = (uintptr_t)arm_thread_state64_get_fp(state);
    int n = 0;
    frames[n++] = (void *)pc;
    bool first = true;
    while (fp != 0 && n < capacity) {
        uintptr_t record[2] = {0, 0};
        vm_size_t size = 0;
        if (vm_read_overwrite(mach_task_self(), (vm_address_t)fp, sizeof(record), (vm_address_t)record, &size) != KERN_SUCCESS
            || size != sizeof(record)) {
            break;
        }
        uintptr_t returnAddress = stripped(record[1]);
        if (first && lr != 0 && lr != returnAddress && n < capacity) {
            // A function that pushed no frame record yet (a leaf) returns to `lr`, which no record holds.
            frames[n++] = (void *)lr;
        }
        first = false;
        if (returnAddress == 0 || n >= capacity) {
            break;
        }
        frames[n++] = (void *)returnAddress;
        if (record[0] <= fp) {
            break;
        }
        fp = record[0];
    }
    return n;
#else
    (void)thread;
    (void)frames;
    (void)capacity;
    return 0;
#endif
}

/// The words of a thread's run state.
static const char *runStateName(integer_t state) {
    switch (state) {
    case TH_STATE_RUNNING: return "running";
    case TH_STATE_STOPPED: return "stopped";
    case TH_STATE_WAITING: return "waiting";
    case TH_STATE_UNINTERRUPTIBLE: return "waiting uninterruptibly";
    case TH_STATE_HALTED: return "halted";
    default: return "in an unknown state";
    }
}

int fabric_test_stall_dump_threads(int descriptor) {
    pthread_mutex_lock(&dumping);
    thread_act_array_t list = NULL;
    mach_msg_type_number_t count = 0;
    if (task_threads(mach_task_self(), &list, &count) != KERN_SUCCESS) {
        pthread_mutex_unlock(&dumping);
        return -1;
    }
    thread_t self = mach_thread_self();
    thread_t main = atomic_load(&ready[0]) ? pthread_mach_thread_np(threads[0]) : MACH_PORT_NULL;
    int shown = 0;
    for (mach_msg_type_number_t index = 0; index < count && shown < FabricStallThreadsShown; index++) {
        thread_t thread = list[index];
        if (thread == self) {
            continue;
        }
        StallThread *entry = &walkedThreads[shown++];
        memset(entry, 0, sizeof(*entry));
        entry->isMain = thread == main;
        thread_identifier_info_data_t identity;
        mach_msg_type_number_t identityCount = THREAD_IDENTIFIER_INFO_COUNT;
        if (thread_info(thread, THREAD_IDENTIFIER_INFO, (thread_info_t)&identity, &identityCount) == KERN_SUCCESS) {
            entry->identifier = identity.thread_id;
        }
        thread_basic_info_data_t basic;
        mach_msg_type_number_t basicCount = THREAD_BASIC_INFO_COUNT;
        if (thread_info(thread, THREAD_BASIC_INFO, (thread_info_t)&basic, &basicCount) == KERN_SUCCESS) {
            entry->runState = basic.run_state;
            entry->cpuUsage = basic.cpu_usage;
        }
        pthread_t posix = pthread_from_mach_thread_np(thread);
        if (posix != NULL) {
            pthread_getname_np(posix, entry->name, sizeof(entry->name));
        }
        // Suspended only while its registers and stack are read: no lock is taken meanwhile, so a thread suspended
        // while it holds one cannot stop the walk.
        if (thread_suspend(thread) == KERN_SUCCESS) {
            entry->frameCount = walkStack(thread, entry->frames, FabricStallWalkFrames);
            entry->walked = true;
            thread_resume(thread);
        }
    }
    for (mach_msg_type_number_t index = 0; index < count; index++) {
        mach_port_deallocate(mach_task_self(), list[index]);
    }
    vm_deallocate(mach_task_self(), (vm_address_t)list, count * sizeof(thread_t));
    mach_port_deallocate(mach_task_self(), self);
    int running = 0;
    for (int index = 0; index < shown; index++) {
        running += walkedThreads[index].runState == TH_STATE_RUNNING ? 1 : 0;
    }
    atomic_store(&lastRunningThreads, running);
    dprintf(descriptor, "test process stall: %d threads besides the stall watch, each read by the watch:\n", shown);
    for (int index = 0; index < shown; index++) {
        StallThread *entry = &walkedThreads[index];
        dprintf(descriptor, "thread %llu%s \"%s\": %s, %d%% of a processor%s\n", (unsigned long long)entry->identifier,
            entry->isMain ? " (main)" : "", entry->name, runStateName(entry->runState), entry->cpuUsage * 100 / TH_USAGE_SCALE,
            entry->walked ? "" : ", not suspended, so no stack");
        if (entry->frameCount > 0) {
            writeFrames(descriptor, entry->frames, entry->frameCount);
        }
    }
    pthread_mutex_unlock(&dumping);
    return shown;
}

uint64_t fabric_test_process_processor_microseconds(void) {
    struct rusage usage;
    if (getrusage(RUSAGE_SELF, &usage) != 0) {
        return 0;
    }
    uint64_t user = (uint64_t)usage.ru_utime.tv_sec * 1000000 + (uint64_t)usage.ru_utime.tv_usec;
    uint64_t system = (uint64_t)usage.ru_stime.tv_sec * 1000000 + (uint64_t)usage.ru_stime.tv_usec;
    return user + system;
}

double fabric_test_machine_load(void) {
    double load[1] = {0};
    return getloadavg(load, 1) == 1 ? load[0] : -1;
}

int fabric_test_machine_processors(void) {
    int processors = 0;
    size_t size = sizeof(processors);
    return sysctlbyname("hw.logicalcpu", &processors, &size, NULL, 0) == 0 ? processors : 0;
}

/// The band of `priority` in `FabricRunnableThreads.bands`.
static int priorityBand(int priority) {
    if (priority <= 4) {
        return 0;
    }
    if (priority <= 19) {
        return 1;
    }
    if (priority <= 30) {
        return 2;
    }
    return priority <= 36 ? 3 : 4;
}

FabricRunnableThreads fabric_test_machine_runnable_threads(void) {
    FabricRunnableThreads found = {{0, 0, 0, 0, 0}, 0, 0};
    int listed = proc_listallpids(NULL, 0);
    if (listed <= 0) {
        return found;
    }
    int capacity = listed + 256;
    pid_t *pids = calloc((size_t)capacity, sizeof(pid_t));
    uint64_t *threadIDs = calloc(8192, sizeof(uint64_t));
    if (pids == NULL || threadIDs == NULL) {
        free(pids);
        free(threadIDs);
        return found;
    }
    int count = proc_listallpids(pids, capacity * (int)sizeof(pid_t));
    found.processes = count > 0 ? count : 0;
    for (int index = 0; index < found.processes; index++) {
        int bytes = proc_pidinfo(pids[index], PROC_PIDLISTTHREADS, 0, threadIDs, 8192 * (int)sizeof(uint64_t));
        if (bytes <= 0) {
            continue;
        }
        found.read += 1;
        for (int thread = 0; thread < bytes / (int)sizeof(uint64_t); thread++) {
            struct proc_threadinfo info;
            if (proc_pidinfo(pids[index], PROC_PIDTHREADINFO, threadIDs[thread], &info, sizeof(info)) == (int)sizeof(info)
                && info.pth_run_state == TH_STATE_RUNNING) {
                found.bands[priorityBand(info.pth_curpri)] += 1;
            }
        }
    }
    free(pids);
    free(threadIDs);
    return found;
}

int fabric_test_children_running_threads(void) {
    pid_t children[512];
    int bytes = proc_listpids(PROC_PPID_ONLY, (uint32_t)getpid(), children, (int)sizeof(children));
    if (bytes <= 0) {
        return 0;
    }
    uint64_t *threadIDs = calloc(8192, sizeof(uint64_t));
    if (threadIDs == NULL) {
        return 0;
    }
    int running = 0;
    for (int index = 0; index < bytes / (int)sizeof(pid_t); index++) {
        if (children[index] <= 0) {
            continue;
        }
        int listed = proc_pidinfo(children[index], PROC_PIDLISTTHREADS, 0, threadIDs, 8192 * (int)sizeof(uint64_t));
        for (int thread = 0; listed > 0 && thread < listed / (int)sizeof(uint64_t); thread++) {
            struct proc_threadinfo info;
            if (proc_pidinfo(children[index], PROC_PIDTHREADINFO, threadIDs[thread], &info, sizeof(info)) == (int)sizeof(info)
                && info.pth_run_state == TH_STATE_RUNNING) {
                running += 1;
            }
        }
    }
    free(threadIDs);
    return running;
}

int fabric_test_stall_dump(int thread, int descriptor, int timeoutMilliseconds) {
    if (!atomic_load(&installed) || thread < 0 || thread >= FabricStallThreads || !atomic_load(&ready[thread])) {
        return -1;
    }
    pthread_mutex_lock(&dumping);
    char byte;
    if (atomic_load(&capture) == CaptureInProgress && read(written[0], &byte, 1) != 1) {
        pthread_mutex_unlock(&dumping);
        return 0;
    }
    atomic_store(&capture, thread);
    int outcome = 0;
    if (pthread_kill(threads[thread], SIGUSR2) == 0) {
        struct pollfd poller = {.fd = written[0], .events = POLLIN, .revents = 0};
        if (poll(&poller, 1, timeoutMilliseconds) == 1 && read(written[0], &byte, 1) == 1) {
            int count = atomic_load(&lastFrameCount);
            writeFrames(descriptor, lastFrames, count);
            writeImages(descriptor, count);
            atomic_store(&capture, CaptureIdle);
            outcome = 1;
        }
    }
    // Cancel a request the handler has not claimed. If it is still capturing, leave its buffers alone
    // until the next caller receives its completion byte.
    atomic_compare_exchange_strong(&capture, &thread, CaptureIdle);
    pthread_mutex_unlock(&dumping);
    return outcome;
}

/// Installs the dump as the bundle loads: the pipe, the SIGUSR2 handler, the main thread's place and the watch thread.
__attribute__((constructor)) static void install(void) {
    atexit(checkTestRunAtExit);
    if (pipe(written) != 0) {
        return;
    }
    for (int end = 0; end < 2; end++) {
        fcntl(written[end], F_SETFL, fcntl(written[end], F_GETFL) | O_NONBLOCK);
        fcntl(written[end], F_SETFD, FD_CLOEXEC);
    }
    struct sigaction action = {0};
    action.sa_handler = writeStack;
    sigemptyset(&action.sa_mask);
    action.sa_flags = SA_RESTART;
    if (sigaction(SIGUSR2, &action, NULL) != 0) {
        return;
    }
    atomic_store(&installed, true);
    if (pthread_main_np()) {
        notePlace(0);
    } else {
        dispatch_async_f(dispatch_get_main_queue(), NULL, noteMain);
    }
    pthread_attr_t attributes;
    pthread_attr_init(&attributes);
    pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    pthread_t watch;
    (void)pthread_create(&watch, &attributes, runWatch, NULL);
    pthread_attr_destroy(&attributes);
}
