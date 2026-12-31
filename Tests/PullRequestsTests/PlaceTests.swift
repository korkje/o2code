import T3Kit
import Testing
@testable import PullRequests

@MainActor @Suite struct PlaceTests {
  /// Resizing the window can make the view, and its `Review`, anew.
  @Test func aPullRequestOpensWhereItWasLeft() throws {
    let data: JSON = ["projectId": "p", "host": "example.com", "repository": "octo/queue", "number": 987]
    let ref = try #require(Request(data, server: "place"))
    let review = Review(ref)
    #expect(review.tab == .summary)
    review.tab = .files
    review.path = "a.swift"
    let again = Review(ref)
    #expect(again.tab == .files && again.path == "a.swift")
  }
}
