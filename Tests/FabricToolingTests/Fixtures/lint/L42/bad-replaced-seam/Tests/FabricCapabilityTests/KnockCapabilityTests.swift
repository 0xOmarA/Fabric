/// Replaces the page's seams with closures of its own: showAsk is a finding, choose is listed as where macOS answers.
func knocksThroughAReplacedSeam(page: Page) {
    var asked = 0
    page.showAsk = { value in asked = value }
    page.choose = { _ in }
    // page.showAsk = { _ in } in a comment is none, and a comparison is none either.
    _ = page.flag == true
    _ = asked
}
