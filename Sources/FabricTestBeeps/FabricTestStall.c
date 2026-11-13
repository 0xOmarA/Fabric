// The stall stack dump (see the header).
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include "FabricTestStall.h"

/// How many threads can be registered, the main thread's place among them, and how many frames a stack shows.
enum { FabricStallThreads = 16, FabricStallFrames = 128 };

/// The registered threads, each published by its `ready` flag; place 0 is the main thread's.
static pthread_t threads[FabricStallThreads];
static atomic_bool ready[FabricStallThreads];
/// The next place `fabric_test_stall_register_current_thread` hands out.
static atomic_int nextPlace = 1;
/// The descriptor the handler writes the stack to, -1 outside a dump (a late handler then writes nothing).
static atomic_int dumpDescriptor = -1;
/// The pipe the handler writes one byte to once the stack is written; both ends non-blocking and closed on exec.
static int written[2] = {-1, -1};
/// Whether the handler and the pipe are installed.
static atomic_bool installed = false;
/// One dump at a time.
static pthread_mutex_t dumping = PTHREAD_MUTEX_INITIALIZER;
/// The frames of the last stack the handler wrote, and how many, for `fabric_test_stall_write_images`.
static void *lastFrames[FabricStallFrames];
static atomic_int lastFrameCount = 0;

/// The default watch, used when FabricTestScratchTesting is not linked: nothing to follow.
__attribute__((weak)) void fabric_test_stall_watch(void) {
}

/// Writes the signalled thread's stack to the dump's descriptor and tells the dump it is written, with
/// async-signal-safe calls only.
static void writeStack(int signal) {
    (void)signal;
    int saved = errno;
    void *frames[FabricStallFrames];
    int count = backtrace(frames, FabricStallFrames);
    int descriptor = atomic_load(&dumpDescriptor);
    if (descriptor >= 0) {
        backtrace_symbols_fd(frames, count, descriptor);
        memcpy(lastFrames, frames, (size_t)count * sizeof(void *));
        atomic_store(&lastFrameCount, count);
    }
    char done = 1;
    (void)write(written[1], &done, 1);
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

void fabric_test_stall_write_images(int descriptor) {
    const void *bases[FabricStallFrames];
    int known = 0;
    int count = atomic_load(&lastFrameCount);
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

int fabric_test_stall_dump(int thread, int descriptor, int timeoutMilliseconds) {
    if (!atomic_load(&installed) || thread < 0 || thread >= FabricStallThreads || !atomic_load(&ready[thread])) {
        return -1;
    }
    pthread_mutex_lock(&dumping);
    char byte;
    while (read(written[0], &byte, 1) == 1) {
    }
    atomic_store(&dumpDescriptor, descriptor);
    atomic_store(&lastFrameCount, 0);
    int outcome = 0;
    if (pthread_kill(threads[thread], SIGUSR2) == 0) {
        struct pollfd poller = {.fd = written[0], .events = POLLIN, .revents = 0};
        if (poll(&poller, 1, timeoutMilliseconds) == 1 && read(written[0], &byte, 1) == 1) {
            outcome = 1;
        }
    }
    atomic_store(&dumpDescriptor, -1);
    pthread_mutex_unlock(&dumping);
    return outcome;
}

/// Installs the dump as the bundle loads: the pipe, the SIGUSR2 handler, the main thread's place and the watch thread.
__attribute__((constructor)) static void install(void) {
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
