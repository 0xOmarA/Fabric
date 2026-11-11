// The AppKit beep guard (see the header). AppKit is reached through the Objective-C runtime alone, so a test process
// without AppKit loads nothing and installs nothing.
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <execinfo.h>
#import <mach-o/getsect.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>
#import <stdatomic.h>
#import <string.h>
#import "FabricTestBeeps.h"

/// A log hook: called on the logging thread, before the call that logged returns, for every message at or above the
/// level it was set for. libsystem_trace exports `os_log_set_hook`, but no SDK header declares it or its message,
/// whose layout is private and changes between releases: the guard reads it only as pointer-sized words, and finds
/// which word holds the format by logging a line of its own (`calibrate`).
typedef void (^FabricLogHook)(uint8_t type, const uintptr_t *message);

/// Sets the process's log hook for messages at `level` and above, returning the hook it replaces.
extern FabricLogHook os_log_set_hook(uint8_t level, FabricLogHook hook);

/// The line the guard logs to find which word of a message holds its format.
#define FABRIC_CALIBRATION_LINE "FabricTestBeeps finds the format of a log line"
/// How many words of a message the calibration reads.
enum { FabricCalibrationWords = 16 };

/// Whether the responder chain's ends are replaced.
static atomic_bool guarding = false;
/// Whether AppKit's sound log is heard.
static atomic_bool listening = false;
/// The beeps recorded so far.
static atomic_long heard = 0;
/// The log hook set before the guard's, which the guard's hands every message on to.
static FabricLogHook previousHook = NULL;
/// Which word of a message holds its format, once the calibration found it; -1 until then.
static atomic_long formatWord = -1;
/// AppKit's own copy of the format `NSBeep()` logs for every beep ("%{public}s Beep!", to its Sound category at debug
/// level, whatever the alert type): the pointer a beep's line carries.
static uintptr_t beepFormat = 0;
/// Where this image's log formats lie, the calibration line's among them.
static uintptr_t ownFormatsStart = 0;
static uintptr_t ownFormatsEnd = 0;
/// `-[NSResponder doCommandBySelector:]` and `-[NSResponder insertText:]` as AppKit implements them.
static IMP originalDoCommand = NULL;
static IMP originalInsertText = NULL;

/// The default listener: the beep stays counted, and FabricTestScratchTesting's strong definition replaces this one.
__attribute__((weak)) void fabric_test_appkit_beep(NSString *beep) {
    (void)beep;
}

/// Counts and hands on one beep, named by what reached the end of the chain and where: the responder's class as it
/// names itself (`-class`), so a window that key-value observing subclassed reads as NSWindow, never as the runtime's
/// NSKVONotifying_NSWindow.
static void hear(id responder, NSString *what) {
    atomic_fetch_add(&heard, 1);
    Class named = ((Class (*)(id, SEL))objc_msgSend)(responder, sel_registerName("class"));
    fabric_test_appkit_beep(
        [NSString stringWithFormat:@"AppKit beeped: %@ at %s, the end of the responder chain", what, class_getName(named)]);
}

/// The responder's next responder.
static id nextResponder(id responder) {
    return ((id (*)(id, SEL))objc_msgSend)(responder, sel_registerName("nextResponder"));
}

/// Whether the responder implements `selector`.
static bool responds(id responder, SEL selector) {
    return ((BOOL (*)(id, SEL, SEL))objc_msgSend)(responder, sel_registerName("respondsToSelector:"), selector);
}

/// AppKit beeps here only for a key down that no responder took; every other event does nothing.
static void noResponderFor(id self, SEL _cmd, SEL eventSelector) {
    (void)_cmd;
    if (eventSelector == sel_registerName("keyDown:")) {
        hear(self, @"a keyDown: nobody handled");
    }
}

/// The four line moves AppKit maps onto their left-to-right forms before it gives up on a command.
static bool mapped(SEL command) {
    static const char *names[] = {"moveToLeftEndOfLine:", "moveToRightEndOfLine:", "moveToLeftEndOfLineAndModifySelection:",
                                  "moveToRightEndOfLineAndModifySelection:"};
    for (unsigned long index = 0; index < sizeof names / sizeof names[0]; index++) {
        if (command == sel_registerName(names[index])) {
            return true;
        }
    }
    return false;
}

/// AppKit's own unless no responder is left to take the command, where AppKit would beep.
static void doCommandBySelector(id self, SEL _cmd, SEL command) {
    if (responds(self, command) || mapped(command) || nextResponder(self) != nil) {
        ((void (*)(id, SEL, SEL))originalDoCommand)(self, _cmd, command);
        return;
    }
    hear(self, [NSString stringWithFormat:@"a %s command nobody handled", sel_getName(command)]);
}

/// AppKit's own unless no responder is left to take the text, where AppKit would beep.
static void insertText(id self, SEL _cmd, id text) {
    if (nextResponder(self) != nil) {
        ((void (*)(id, SEL, id))originalInsertText)(self, _cmd, text);
        return;
    }
    hear(self, @"text nobody inserted");
}

/// The function `NSBeep()` returns to, as the symbol table names it, read from the stack of the beep being logged: the
/// method that beeped, or the caller of a method that ends in the beep.
static NSString *beepCaller(void) {
    void *frames[64];
    int count = backtrace(frames, 64);
    for (int index = 0; index + 1 < count; index++) {
        Dl_info frame;
        if (dladdr(frames[index], &frame) == 0 || frame.dli_sname == NULL || strcmp(frame.dli_sname, "NSBeep") != 0) {
            continue;
        }
        Dl_info caller;
        if (dladdr(frames[index + 1], &caller) != 0 && caller.dli_sname != NULL) {
            return [NSString stringWithUTF8String:caller.dli_sname];
        }
        return @"an unnamed function";
    }
    return @"an unknown caller";
}

/// The log formats of the image that holds `address`: its `__TEXT,__oslogstring` section.
static const char *formatsOfImage(const void *address, unsigned long *size) {
    Dl_info image;
    if (dladdr(address, &image) == 0 || image.dli_fbase == NULL) {
        return NULL;
    }
    return (const char *)getsectiondata((const struct mach_header_64 *)image.dli_fbase, "__TEXT", "__oslogstring", size);
}

/// The whole string `text` among `size` bytes of NUL-separated strings at `strings`, or NULL.
static const char *wholeString(const char *strings, unsigned long size, const char *text) {
    size_t length = strlen(text) + 1;
    const char *end = strings + size;
    for (const char *from = strings; from != NULL && (size_t)(end - from) >= length;) {
        const char *found = memmem(from, (size_t)(end - from), text, length);
        if (found == NULL || found == strings || found[-1] == '\0') {
            return found;
        }
        from = found + 1;
    }
    return NULL;
}

/// Hears every `NSBeep()` through the line it logs as it beeps, whatever called it: the text system, a control, a menu,
/// a window's own key handling. The hook sees every debug-level line of the process: once calibrated it compares one
/// word of each with AppKit's beep format and hands it on; while calibrating it reads a word as a string only when it
/// points into this image's own formats.
static void hook(uint8_t type, const uintptr_t *message) {
    long word = atomic_load_explicit(&formatWord, memory_order_relaxed);
    if (word >= 0) {
        if (type == OS_LOG_TYPE_DEBUG && message[word] == beepFormat) {
            atomic_fetch_add(&heard, 1);
            fabric_test_appkit_beep([NSString stringWithFormat:@"AppKit beeped: NSBeep() from %@", beepCaller()]);
        }
        return;
    }
    for (long index = 0; index < FabricCalibrationWords; index++) {
        uintptr_t value = message[index];
        if (value >= ownFormatsStart && value < ownFormatsEnd && strcmp((const char *)value, FABRIC_CALIBRATION_LINE) == 0) {
            atomic_store(&formatWord, index);
            return;
        }
    }
}

/// Logs the calibration line, which the hook finds the format word by, and reports whether it found it.
static bool calibrate(void) {
    os_log_t log = os_log_create("app.fabric.test-beeps", "calibration");
    os_log_debug(log, FABRIC_CALIBRATION_LINE);
    return atomic_load(&formatWord) >= 0;
}

/// Sets the log hook once AppKit's beep format (in the image of `appKitCode`, a function of AppKit's) and this image's
/// formats are found, and keeps it only when the calibration found the format word; otherwise the process's previous
/// hook is restored and nothing is heard.
static void listen(const void *appKitCode) {
    unsigned long appKitSize = 0;
    unsigned long ownSize = 0;
    const char *appKitFormats = formatsOfImage(appKitCode, &appKitSize);
    const char *ownFormats = formatsOfImage((const void *)&listen, &ownSize);
    const char *format = appKitFormats == NULL ? NULL : wholeString(appKitFormats, appKitSize, "%{public}s Beep!");
    if (format == NULL || ownFormats == NULL) {
        return;
    }
    beepFormat = (uintptr_t)format;
    ownFormatsStart = (uintptr_t)ownFormats;
    ownFormatsEnd = (uintptr_t)ownFormats + ownSize;
    previousHook = os_log_set_hook(OS_LOG_TYPE_DEBUG, ^(uint8_t type, const uintptr_t *message) {
        hook(type, message);
        if (previousHook != NULL) {
            previousHook(type, message);
        }
    });
    if (!calibrate()) {
        os_log_set_hook(OS_LOG_TYPE_DEBUG, previousHook);
        return;
    }
    atomic_store(&listening, true);
}

/// Installs the guard once, as the test bundle loads, after AppKit (a dependency) has loaded.
__attribute__((constructor)) static void install(void) {
    Class responder = objc_getClass("NSResponder");
    if (responder == Nil || atomic_load(&guarding)) {
        return;
    }
    Method doCommand = class_getInstanceMethod(responder, sel_registerName("doCommandBySelector:"));
    Method insert = class_getInstanceMethod(responder, sel_registerName("insertText:"));
    Method noResponder = class_getInstanceMethod(responder, sel_registerName("noResponderFor:"));
    if (doCommand == NULL || insert == NULL || noResponder == NULL) {
        return;
    }
    originalDoCommand = method_setImplementation(doCommand, (IMP)doCommandBySelector);
    originalInsertText = method_setImplementation(insert, (IMP)insertText);
    method_setImplementation(noResponder, (IMP)noResponderFor);
    atomic_store(&guarding, true);
    Class sound = objc_getClass("NSSound");
    SEL setAlertType = sel_registerName("_setAlertType:");
    if (sound != Nil && class_respondsToSelector(object_getClass(sound), setAlertType)) {
        ((void (*)(id, SEL, long))objc_msgSend)((id)sound, setAlertType, 0);
    }
    listen((const void *)originalDoCommand);
}

bool fabric_test_beeps_guarding(void) {
    return atomic_load(&guarding);
}

bool fabric_test_beeps_listening(void) {
    return atomic_load(&listening);
}

bool fabric_test_beeps_silent(void) {
    Class sound = objc_getClass("NSSound");
    SEL alertType = sel_registerName("_alertType");
    if (sound == Nil || !class_respondsToSelector(object_getClass(sound), alertType)) {
        return false;
    }
    return ((long (*)(id, SEL))objc_msgSend)((id)sound, alertType) == 0;
}

long fabric_test_beeps_heard(void) {
    return atomic_load(&heard);
}
