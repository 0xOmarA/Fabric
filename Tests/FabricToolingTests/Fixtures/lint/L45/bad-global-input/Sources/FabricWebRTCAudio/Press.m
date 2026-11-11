#import <ApplicationServices/ApplicationServices.h>

// CGWarpMouseCursorPosition(point) in a comment posts nothing.
void FabricPress(CGEventRef event) {
    CGEventPost(kCGHIDEventTap, event);
    /* IOHIDPostEvent(connect, 0, location, data, 0, 0, 0); */
}
