import FabricCore
import FabricNotify
import Testing

/// PN-T11: every row of PN 1.3.4's classification table.
struct ArrivalClassifierTests {
    /// The rows of PN 1.3.4: a continuous window of at most 120 s is live whatever the age (70 s, negative,
    /// unknown); a window over 120 s, an unobserved window and a fetched placement classify by clamped age; a
    /// negative age clamps to zero; a known age above a continuous span clamps to the span; an unknown age outside
    /// a short window is catch-up.
    @Test func arrivalClassifierTable() {
        // Arrange
        let short = ObservationWindow.continuous(span: .seconds(30))
        let long = ObservationWindow.continuous(span: .seconds(600))
        let rows: [(ArrivalEvidence, ArrivalClass)] = [
            (.stream(short, EventAge.atReceipt(reportedMilliseconds: 70_000, window: .unobserved)), .live),
            (.stream(short, EventAge.atReceipt(reportedMilliseconds: -300_000, window: short)), .live),
            (.stream(short, .unknown(.notReportedByServer)), .live),
            (.stream(.continuous(span: .seconds(120)), .unknown(.notReportedByServer)), .live),
            (.stream(long, EventAge.atReceipt(reportedMilliseconds: 119_000, window: long)), .live),
            (.stream(long, EventAge.atReceipt(reportedMilliseconds: 121_000, window: long)), .catchUp),
            (.stream(.unobserved, EventAge.atReceipt(reportedMilliseconds: 5_000, window: .unobserved)), .live),
            (.stream(.unobserved, EventAge.atReceipt(reportedMilliseconds: 3_600_000, window: .unobserved)), .catchUp),
            (.stream(.unobserved, EventAge.atReceipt(reportedMilliseconds: -90_000, window: .unobserved)), .live),
            (.stream(long, .unknown(.notReportedByServer)), .catchUp),
            (.stream(.unobserved, .unknown(.notReportedByServer)), .catchUp),
            (.fetched(EventAge.atReceipt(reportedMilliseconds: 60_000, window: .unobserved)), .live),
            (.fetched(EventAge.atReceipt(reportedMilliseconds: 7_200_000, window: .unobserved)), .catchUp),
            (.fetched(.unknown(.notReportedByServer)), .catchUp),
            (.stream(.continuous(span: .seconds(200)), EventAge.atReceipt(reportedMilliseconds: 900_000, window: .continuous(span: .seconds(100)))), .live),
        ]

        // Act
        let classes = rows.map { ArrivalClassifier.classify($0.0, liveBound: ArrivalClassifier.liveBound) }

        // Assert
        #expect(classes == rows.map(\.1))
    }

    /// A known age above a continuous window's span is clamped to the span, and a negative age to zero
    /// (backbone 3.7), which is what makes the window bound decisive.
    @Test func clampedAgesStayInsideTheWindow() {
        // Arrange
        let window = ObservationWindow.continuous(span: .seconds(45))

        // Act
        let above = EventAge.atReceipt(reportedMilliseconds: 900_000, window: window)
        let negative = EventAge.atReceipt(reportedMilliseconds: -5_000, window: window)
        let absent = EventAge.atReceipt(reportedMilliseconds: nil, window: window)

        // Assert
        #expect(above == EventAge.atReceipt(reportedMilliseconds: 45_000, window: .unobserved))
        #expect(negative == EventAge.atReceipt(reportedMilliseconds: 0, window: .unobserved))
        #expect(absent == .unknown(.notReportedByServer))
    }

    /// Only windows that are not continuous within 120 s open a catch-up episode.
    @Test func onlyLongOrUnobservedWindowsOpenEpisodes() {
        // Arrange
        let windows: [ObservationWindow] = [.continuous(span: .seconds(119)), .continuous(span: .seconds(120)), .continuous(span: .seconds(121)), .unobserved]

        // Act
        let opens = windows.map { ArrivalClassifier.opensEpisode($0, liveBound: ArrivalClassifier.liveBound) }

        // Assert
        #expect(opens == [false, false, true, true])
    }
}
