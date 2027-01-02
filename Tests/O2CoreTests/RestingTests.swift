import CoreGraphics
import Testing

@testable import O2Core

struct RestingTests {
  private let here = CGPoint(x: 100, y: 200), now = ContinuousClock.now

  @Test func opensUntilSentAway() {
    var resting = Resting()
    #expect(resting.mayOpen(at: here))
    resting.sendAway(at: here)
    #expect(!resting.mayOpen(at: here))
    #expect(!resting.mayOpen(at: CGPoint(x: 101, y: 201)))
    #expect(resting.mayOpen(at: CGPoint(x: 100, y: 240)))
  }

  @Test func followsFromRowToRow() {
    var resting = Resting()
    #expect(!resting.isFollowing(isOpen: false, at: now))
    #expect(resting.isFollowing(isOpen: true, at: now))
    resting.close(at: now)
    #expect(resting.isFollowing(isOpen: false, at: now + .milliseconds(200)))
    #expect(!resting.isFollowing(isOpen: false, at: now + .milliseconds(500)))
  }

  @Test func aClickEndsFollowing() {
    var resting = Resting()
    resting.close(at: now)
    resting.sendAway(at: here)
    #expect(!resting.isFollowing(isOpen: false, at: now + .milliseconds(50)))
  }
}
