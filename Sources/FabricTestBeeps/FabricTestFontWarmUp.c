// The font warm-up of every test process (see FabricTestStall.h).
#include <CoreFoundation/CoreFoundation.h>
#include <CoreText/CoreText.h>
#include <dispatch/dispatch.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include "FabricTestStall.h"

/// How long the main queue waits for the warm-up when FABRIC_FONT_WARMUP_SECONDS names no bound, and how long the
/// requesting thread gets to write its stack when it does not finish.
enum { FabricFontWarmUpSeconds = 60, FabricFontStackMilliseconds = 10000 };

/// One character of each maths repertoire the typesetter draws, as FabricTextLayout's `FontRegistryWarmUp` types them:
/// italic, bold, double-struck, script and fraktur letters, italic Greek, large operators, integrals, relations,
/// arrows, delimiters, primes and accents. Typesetting them makes each of their fallback fonts, serially.
static const UInt32 mathsSample[] = {
    0x1D465, 0x1D6FC, 0x1D400, 0x1D538, 0x211D, 0x1D49C, 0x1D504, 0x2211, 0x220F, 0x222B, 0x222C, 0x222E, 0x2A01,
    0x2264, 0x2260, 0x2192, 0x27F9, 0x27E8, 0x27E9, 0x2016, 0x230A, 0x221A, 0x221E, 0x2032, 0x02C6, 0x2212,
};

/// Signalled once the warm-up's fonts exist.
static dispatch_semaphore_t warmed = NULL;
/// The warm-up thread's place with the stall dump, -1 until it registered.
static atomic_int requester = -1;
/// Whether the warm-up finished.
static atomic_bool finished = false;
/// Whether the main queue's wait saw it finish.
static atomic_bool gated = false;

int fabric_test_fonts_warmed(void) {
    return atomic_load(&finished) ? 1 : 0;
}

int fabric_test_fonts_gated(void) {
    return atomic_load(&gated) ? 1 : 0;
}

/// Makes the system font and typesets the maths sample in it, then signals `warmed`.
static void *warmUpFonts(void *unused) {
    (void)unused;
    atomic_store(&requester, fabric_test_stall_register_current_thread());
    CTFontRef font = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, 13, NULL);
    CFStringRef text = CFStringCreateWithBytes(
        NULL, (const UInt8 *)mathsSample, sizeof(mathsSample), kCFStringEncodingUTF32LE, false);
    if (font != NULL && text != NULL) {
        const void *keys[] = {kCTFontAttributeName};
        const void *values[] = {font};
        CFDictionaryRef attributes = CFDictionaryCreate(
            NULL, keys, values, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CFAttributedStringRef string = CFAttributedStringCreate(NULL, text, attributes);
        CTLineRef line = CTLineCreateWithAttributedString(string);
        (void)CTLineGetGlyphCount(line);
        CFRelease(line);
        CFRelease(string);
        CFRelease(attributes);
    }
    if (text != NULL) {
        CFRelease(text);
    }
    if (font != NULL) {
        CFRelease(font);
    }
    atomic_store(&finished, true);
    dispatch_semaphore_signal(warmed);
    return NULL;
}

/// The bound FABRIC_FONT_WARMUP_SECONDS names (whole seconds, at least 1), else the default.
static long warmUpBound(void) {
    const char *named = getenv("FABRIC_FONT_WARMUP_SECONDS");
    if (named != NULL) {
        char *end = NULL;
        long seconds = strtol(named, &end, 10);
        if (end != named && *end == '\0' && seconds >= 1) {
            return seconds;
        }
    }
    return FabricFontWarmUpSeconds;
}

/// Runs on the main queue ahead of every main-actor test: waits for the warm-up within its bound, or writes why the
/// process stops and the requesting thread's stack, and exits.
static void awaitWarmUp(void *unused) {
    (void)unused;
    long seconds = warmUpBound();
    if (dispatch_semaphore_wait(warmed, dispatch_time(DISPATCH_TIME_NOW, (int64_t)seconds * (int64_t)NSEC_PER_SEC)) == 0) {
        atomic_store(&gated, true);
        return;
    }
    dprintf(STDERR_FILENO,
        "test process: the font server did not answer the process's first font request in %ld s; the stack of the "
        "requesting thread:\n",
        seconds);
    if (fabric_test_stall_dump(atomic_load(&requester), STDERR_FILENO, FabricFontStackMilliseconds) == 1) {
        fabric_test_stall_write_images(STDERR_FILENO);
    }
    (void)fabric_test_stall_dump_threads(STDERR_FILENO);
    _exit(70);
}

/// Starts the warm-up as the bundle loads, and queues its bounded wait on the main queue, where it runs before any
/// main-actor work the tests enqueue later.
__attribute__((constructor)) static void installFontWarmUp(void) {
    warmed = dispatch_semaphore_create(0);
    dispatch_async_f(dispatch_get_main_queue(), NULL, awaitWarmUp);
    pthread_attr_t attributes;
    pthread_attr_init(&attributes);
    pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    pthread_t thread;
    if (pthread_create(&thread, &attributes, warmUpFonts, NULL) != 0) {
        dispatch_semaphore_signal(warmed);
    }
    pthread_attr_destroy(&attributes);
}
