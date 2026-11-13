// The crash file of a test copy (see the header). Debug builds only: a release build compiles this file to nothing,
// so the owner's app holds no handler and crashes as macOS crashes any app, with its normal crash report.
#include "FabricCrashFile.h"

#if DEBUG
#include <crt_externs.h>
#include <dlfcn.h>
#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ucontext.h>
#include <unistd.h>

/// How many frames the stack shows, the longest file path kept, and the alternate stack's size.
enum { CrashFrames = 128, CrashPathLength = 1024, CrashAltStack = 64 * 1024 };

/// The file the handler opens, prepared at install (empty: standard error only).
static char crashPath[CrashPathLength];
/// "app" or "agent", from the launch arguments.
static const char *roleName = "app";
/// This process's id as text, prepared at install.
static char pidText[24];
/// The stack the handlers run on, so a stack overflow of the main thread still reaches its handler.
static char alternateStack[CrashAltStack];
/// The signals handled.
static const int handledSignals[] = {SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE, SIGSYS};

/// Writes `text` whole to `descriptor`, with async-signal-safe calls only.
static void put(int descriptor, const char *text) {
    size_t left = strlen(text);
    while (left > 0) {
        ssize_t written = write(descriptor, text, left);
        if (written <= 0) {
            return;
        }
        text += written;
        left -= (size_t)written;
    }
}

/// `value` in decimal into `buffer` (at least 24 bytes).
static void decimal(uint64_t value, char *buffer) {
    char reversed[24];
    int count = 0;
    do {
        reversed[count++] = (char)('0' + value % 10);
        value /= 10;
    } while (value > 0 && count < 23);
    for (int index = 0; index < count; index++) {
        buffer[index] = reversed[count - 1 - index];
    }
    buffer[count] = 0;
}

/// `value` in hexadecimal with a 0x prefix into `buffer` (at least 24 bytes).
static void hexadecimal(uint64_t value, char *buffer) {
    static const char digits[] = "0123456789abcdef";
    buffer[0] = '0';
    buffer[1] = 'x';
    for (int index = 0; index < 16; index++) {
        buffer[2 + index] = digits[(value >> (60 - 4 * index)) & 0xf];
    }
    buffer[18] = 0;
}

/// The signal's name.
static const char *signalName(int signal) {
    switch (signal) {
    case SIGSEGV: return "SIGSEGV";
    case SIGBUS: return "SIGBUS";
    case SIGILL: return "SIGILL";
    case SIGTRAP: return "SIGTRAP";
    case SIGABRT: return "SIGABRT";
    case SIGFPE: return "SIGFPE";
    case SIGSYS: return "SIGSYS";
    default: return "signal";
    }
}

/// The interrupted program counter.
static void *interruptedAddress(void *context) {
    ucontext_t *user = context;
    if (user == NULL || user->uc_mcontext == NULL) {
        return NULL;
    }
#if defined(__arm64__)
    return (void *)(uintptr_t)user->uc_mcontext->__ss.__pc;
#elif defined(__x86_64__)
    return (void *)(uintptr_t)user->uc_mcontext->__ss.__rip;
#else
    return NULL;
#endif
}

/// Writes one `image <load address> <path>` line for each image the frames lie in (at most CrashFrames), so a reader can
/// name every frame exactly with `atos -o <path> -l <load address>`, internal symbols included.
static void images(int descriptor, void *pc, void **frames, int count) {
    const void *seen[CrashFrames + 1];
    int known = 0;
    for (int index = -1; index < count; index++) {
        Dl_info info;
        void *address = index < 0 ? pc : frames[index];
        if (address == NULL || dladdr(address, &info) == 0 || info.dli_fname == NULL) {
            continue;
        }
        bool listed = false;
        for (int other = 0; other < known; other++) {
            listed = listed || seen[other] == info.dli_fbase;
        }
        if (listed) {
            continue;
        }
        seen[known++] = info.dli_fbase;
        char number[24];
        hexadecimal((uint64_t)(uintptr_t)info.dli_fbase, number);
        put(descriptor, "image ");
        put(descriptor, number);
        put(descriptor, " ");
        put(descriptor, info.dli_fname);
        put(descriptor, "\n");
    }
}

/// Writes the crash's account to `descriptor`: one line naming the signal, the role, the process and the fault address,
/// the interrupted frame, the stack the handler sees (each frame as `backtrace_symbols_fd` names it), and the images.
static void account(int descriptor, int signal, siginfo_t *info, void *pc, void **frames, int count) {
    char number[24];
    put(descriptor, "fabric test crash: ");
    put(descriptor, signalName(signal));
    put(descriptor, " (signal ");
    decimal((uint64_t)signal, number);
    put(descriptor, number);
    put(descriptor, ") in the ");
    put(descriptor, roleName);
    put(descriptor, " role, pid ");
    put(descriptor, pidText);
    put(descriptor, ", fault address ");
    hexadecimal((uint64_t)(uintptr_t)(info != NULL ? info->si_addr : NULL), number);
    put(descriptor, number);
    put(descriptor, "\ncrashed at:\n");
    if (pc != NULL) {
        backtrace_symbols_fd(&pc, 1, descriptor);
    }
    put(descriptor, "stack:\n");
    backtrace_symbols_fd(frames, count, descriptor);
    images(descriptor, pc, frames, count);
    put(descriptor, "end of stack\n");
}

/// The handler of every fatal signal: writes the account to the crash file and standard error, then ends the process
/// with FABRIC_CRASH_FILE_EXIT_BASE plus the signal, so it never dies of the signal (which is what makes a crash report).
static void handleCrash(int signal, siginfo_t *info, void *context) {
    void *frames[CrashFrames];
    int count = backtrace(frames, CrashFrames);
    void *pc = interruptedAddress(context);
    if (crashPath[0] != 0) {
        int descriptor = open(crashPath, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
        if (descriptor >= 0) {
            account(descriptor, signal, info, pc, frames, count);
            close(descriptor);
        }
    }
    account(STDERR_FILENO, signal, info, pc, frames, count);
    _exit(FABRIC_CRASH_FILE_EXIT_BASE + signal);
}

/// Whether the launch arguments select the agent role (`LaunchRole.agentArgument`).
static bool isAgent(void) {
    int count = *_NSGetArgc();
    char **arguments = *_NSGetArgv();
    for (int index = 1; index < count; index++) {
        if (arguments[index] != NULL && strcmp(arguments[index], "--fabric-role=agent") == 0) {
            return true;
        }
    }
    return false;
}

__attribute__((noinline, noreturn)) void fabric_crash_file_trap(void) {
    sigset_t trap;
    sigemptyset(&trap);
    sigaddset(&trap, SIGTRAP);
    pthread_sigmask(SIG_UNBLOCK, &trap, NULL);
    __builtin_trap();
}

int fabric_crash_file_install(void) {
    roleName = isAgent() ? "agent" : "app";
    decimal((uint64_t)getpid(), pidText);
    const char *root = getenv("FABRIC_DATA_ROOT");
    crashPath[0] = 0;
    if (root != NULL && root[0] == '/') {
        size_t needed = strlen(root) + strlen("/crash-") + strlen(roleName) + 1 + strlen(pidText) + strlen(".txt") + 1;
        if (needed <= CrashPathLength) {
            strcpy(crashPath, root);
            strcat(crashPath, "/crash-");
            strcat(crashPath, roleName);
            strcat(crashPath, "-");
            strcat(crashPath, pidText);
            strcat(crashPath, ".txt");
        }
    }
    stack_t stack = {.ss_sp = alternateStack, .ss_size = sizeof(alternateStack), .ss_flags = 0};
    if (sigaltstack(&stack, NULL) != 0) {
        return -1;
    }
    struct sigaction action = {0};
    action.sa_sigaction = handleCrash;
    sigemptyset(&action.sa_mask);
    action.sa_flags = SA_SIGINFO | SA_ONSTACK | SA_RESETHAND;
    for (size_t index = 0; index < sizeof(handledSignals) / sizeof(handledSignals[0]); index++) {
        if (sigaction(handledSignals[index], &action, NULL) != 0) {
            return -1;
        }
    }
    return 0;
}

#endif
