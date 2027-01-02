import Testing

@testable import O2Core

struct SlotsTests {
  private let all: (Int) -> Bool = { _ in true }
  private let none: (Int) -> Bool = { _ in false }

  @Test func staysWhereItWasPickedUp() {
    let slots = Slots(heights: [28, 46, 46, 46], block: 2..<3)
    #expect(slots.nearest(to: 74, allows: all, takes: none) == slots.home)
    #expect(slots.nearest(to: 90, allows: all, takes: none) == slots.home)
    #expect(slots.shifts(for: slots.home) == [0, 0, 0, 0])
  }

  @Test func othersStepAside() {
    let slots = Slots(heights: [28, 46, 46, 46], block: 2..<3)
    #expect(slots.nearest(to: 40, allows: all, takes: none) == .before(1))
    #expect(slots.shifts(for: .before(1)) == [0, 46, 0, 0])
    #expect(slots.top(of: .before(1)) == 28)
    #expect(slots.nearest(to: 110, allows: all, takes: none) == .before(4))
    #expect(slots.shifts(for: .before(4)) == [0, 0, 0, -46])
    #expect(slots.top(of: .before(4)) == 120)
  }

  @Test func landsOnlyWhereItMay() {
    let slots = Slots(heights: [46, 46, 46, 46], block: 0..<1)
    #expect(slots.nearest(to: 138, allows: { $0 == 2 }, takes: none) == .before(2))
    #expect(slots.nearest(to: 138, allows: none, takes: none) == slots.home)
  }

  @Test func foldedGroupTakesIt() {
    let slots = Slots(heights: [28, 28, 46], block: 2..<3)
    #expect(slots.nearest(to: 42, allows: all, takes: { $0 == 1 }) == .into(1))
    #expect(slots.nearest(to: 30, allows: all, takes: { $0 == 1 }) == .before(1))
    #expect(slots.shifts(for: .into(1)) == [0, 0, 0])
  }

  @Test func groupMovesAsOne() {
    let slots = Slots(heights: [46, 28, 46, 46, 46], block: 1..<4)
    #expect(slots.blockHeight == 120)
    #expect(slots.nearest(to: 80, allows: all, takes: none) == .before(5))
    #expect(slots.shifts(for: .before(5)) == [0, 0, 0, 0, -120])
    #expect(slots.shifts(for: .before(0)) == [120, 0, 0, 0, 0])
  }
}
