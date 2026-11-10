import Testing

struct HIDTests {
    @Test func posts() {
        IOHIDPostEvent(connect, type, location, data, 0, 0, 0)
        event.postToPSN(processSerialNumber: &psn)
    }
}
