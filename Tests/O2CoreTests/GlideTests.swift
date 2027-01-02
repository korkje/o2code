import Testing

@testable import O2Core

@Suite struct GlideTests {
  private func frames(_ rate: Double, _ way: Double) -> [Double] {
    var places = [0.0]
    while places.last! != way, places.count < 1_000 { places.append(Glide.next(from: places.last!, to: way, after: 1 / rate)) }
    return places
  }

  @Test(arguments: [60.0, 120.0]) func arrivesSoonAndNeverTurnsBack(rate: Double) {
    for way in [3.0, 40, 400] {
      let places = frames(rate, way)
      #expect(places.last == way && zip(places, places.dropFirst()).allSatisfy { $0 < $1 })
      #expect(Double(places.count) / rate < 0.7)
      #expect((places.dropFirst(Int(rate * 0.2)).first ?? way) > way * 0.8)
    }
  }

  @Test func goesStraightToAnEndThatCameNearer() {
    #expect(Glide.next(from: 100, to: 60, after: 1 / 60) == 60)
    #expect(Glide.next(from: 100, to: 100.3, after: 1 / 60) == 100.3)
  }
}
