import Testing

struct HIDTests {
    @Test func posts() {
        IOHIDPostEvent(connect, type, location, data, 0, 0, 0)
        event.postToPSN(processSerialNumber: &psn)
    }

    @Test func tapsAndAccessibilityKeys() {
        AXUIElementPostKeyboardEvent(application, 0, 36, true)
        CGEventTapPostEvent(proxy, event)
        event.tapPostEvent(proxy)
    }
}
