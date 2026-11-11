import Testing

struct ClickTests {
    @Test func clicks() {
        NotificationCenterUI.click(found)
        bundle.launch()
        window.button.click()
    }
}
