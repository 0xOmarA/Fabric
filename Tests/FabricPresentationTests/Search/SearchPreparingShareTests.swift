import FabricPresentation
import FabricSearch
import Testing

/// N28S-1: "Still preparing search: n% of messages are searchable so far" only while some message is not searchable yet;
/// an account whose three messages are all searchable says nothing of preparing, where it read 99%.
@Suite
struct SearchPreparingShareTests {
    /// Everything searchable, or nothing preparing, says nothing; a part says its share, never 100.
    @Test func theShareShowsOnlyWhileSomethingIsLeft() {
        // Arrange
        let cases: [SearchPreparing?] = [nil, SearchPreparing(searchable: 3, total: 3), SearchPreparing(searchable: 0, total: 0),
                                         SearchPreparing(searchable: 1_300, total: 1_700), SearchPreparing(searchable: 1_699, total: 1_700)]

        // Act
        let shares = cases.map(SeamResultsSource.indexingPercent(of:))

        // Assert
        #expect(shares == [nil, nil, nil, 76, 99])
    }
}
