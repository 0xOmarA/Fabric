// The AppKit beep guard (see the header). Only the Objective-C runtime is used, so a test process without AppKit loads
// nothing and installs nothing.
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdatomic.h>
#import "FabricTestBeeps.h"

/// Whether the responder chain's ends are replaced.
static atomic_bool guarding = false;
/// The beeps recorded so far.
static atomic_long heard = 0;
/// `-[NSResponder doCommandBySelector:]` and `-[NSResponder insertText:]` as AppKit implements them.
static IMP originalDoCommand = NULL;
static IMP originalInsertText = NULL;

/// The default listener: the beep stays counted, and FabricTestScratchTesting's strong definition replaces this one.
__attribute__((weak)) void fabric_test_appkit_beep(NSString *beep) {
    (void)beep;
}

/// Counts and hands on one beep, named by what reached the end of the chain and where.
static void hear(id responder, NSString *what) {
    atomic_fetch_add(&heard, 1);
    fabric_test_appkit_beep([NSString stringWithFormat:@"AppKit beeped: %@ at %s, the end of the responder chain", what,
                                                       class_getName(object_getClass(responder))]);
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
}

bool fabric_test_beeps_guarding(void) {
    return atomic_load(&guarding);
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
