/// Text that sorts rows. To move a row, it gets a key between those of its new neighbours, so the
/// others stay as they are. T3 makes keys the same way, and the two apps can be mixed.
enum OrderKey {
  private static let digits = Array("abcdefghijklmnopqrstuvwxyz".utf8)
  private static let zero = UInt8(ascii: "0")  // Starts the keys made from a time.

  /// `nil` when nothing fits between them.
  static func between(_ low: String?, _ high: String?) -> String? {
    let low = Array((low ?? "").utf8), high = Array((high ?? "").utf8)
    guard low.isEmpty || isValid(low), high.isEmpty || isValid(high) else { return nil }
    guard high.isEmpty || low.lexicographicallyPrecedes(high) else { return nil }
    let key: [UInt8] =
      if high.first == zero { [zero] + middle(low.dropFirst(), high.dropFirst()) }
      else if low.first == zero { [zero] + middle(low.dropFirst(), []) }
      else { middle(low[...], high[...]) }
    return String(decoding: key, as: UTF8.self)
  }

  private static func isValid(_ key: [UInt8]) -> Bool {
    let letters = key.first == zero ? key.dropFirst() : key[...]
    // Nothing would fit before a key that ends in the lowest letter.
    return letters.allSatisfy(digits.contains) && letters.last != nil && letters.last != digits[0]
  }

  private static func middle(_ low: ArraySlice<UInt8>, _ high: ArraySlice<UInt8>) -> [UInt8] {
    if !high.isEmpty {
      var low = low, high = high
      var shared: [UInt8] = []
      while let next = high.first, (low.first ?? digits[0]) == next {
        shared.append(next)
        low = low.dropFirst()
        high = high.dropFirst()
      }
      if !shared.isEmpty { return shared + middle(low, high) }
    }
    let from = low.first.map { Int($0 - digits[0]) } ?? 0
    let to = high.first.map { Int($0 - digits[0]) } ?? digits.count
    if to - from > 1 { return [digits[(from + to + 1) / 2]] }
    if high.count > 1 { return [high.first!] }
    return [digits[from]] + middle(low.dropFirst(), [])
  }

  /// Keys spread evenly, with room between them.
  private static func spread(_ count: Int) -> [String] {
    var length = 2
    var space = 26 * 26
    while space <= (count + 1) * 2 {
      length += 1
      space *= 26
    }
    return (1...max(count, 1)).prefix(count).map { index in
      var rest = Int((Double(space) / Double(count + 1) * Double(index)).rounded())
      if rest % 26 == 0 { rest += 1 }
      var key: [UInt8] = []
      for _ in 0..<length {
        key.append(digits[rest % 26])
        rest /= 26
      }
      return String(decoding: key.reversed(), as: UTF8.self)
    }
  }

  /// The keys to change so that `moved` stays where it is in `order`: just its own when there is
  /// room, those around it when they share a key, and all of them as the last resort.
  static func assign<ID: Hashable>(_ moved: ID, in order: [ID], keys: [ID: String], top: String?, canWrite: (ID) -> Bool) -> [(id: ID, key: String)] {
    guard let place = order.firstIndex(of: moved) else { return [] }
    let shown = Set(order)
    let hidden = Set(keys.filter { !shown.contains($0.key) }.values)
    func fit(_ low: String?, _ high: String?) -> String? {
      // A row at the top goes below whatever happens next, so it starts from the present.
      let start = low == nil && top != nil && (high == nil || precedes(top!, high!)) ? top : low
      var key = between(start, high)
      while let taken = key, hidden.contains(taken) { key = between(taken, high) }
      return key
    }
    let before = place > 0 ? keys[order[place - 1]] : nil
    let after = place < order.count - 1 ? keys[order[place + 1]] : nil
    if place == 0 || before != nil, place == order.count - 1 || after != nil, let key = fit(before, after) { return [(moved, key)] }

    if let before, before == after {
      var first = place - 1, last = place + 1
      while first > 0, keys[order[first - 1]] == before { first -= 1 }
      while last + 1 < order.count, keys[order[last + 1]] == before { last += 1 }
      let halves = [first...place, place...last]
      for half in last - place < place - first ? halves.reversed() : halves {
        var low = half.lowerBound == 0 ? nil : keys[order[half.lowerBound - 1]]
        let high = half.upperBound + 1 == order.count ? nil : keys[order[half.upperBound + 1]]
        var changes: [(id: ID, key: String)] = []
        for id in order[half] {
          guard canWrite(id), let key = fit(low, high) else { break }
          changes.append((id, key))
          low = key
        }
        if changes.count == half.count { return changes }
      }
    }

    let fresh = spread(order.count + hidden.count).filter { !hidden.contains($0) }
    return zip(order, fresh).filter { keys[$0] != $1 }.map { (id: $0, key: $1) }
  }

  /// Keys for rows that go between two others and stay together, or `nil` when they don't fit.
  static func within(_ low: String?, _ high: String?, count: Int, taken: Set<String>, top: String?) -> [String]? {
    var low = low == nil && top != nil && (high == nil || precedes(top!, high!)) ? top : low
    var keys: [String] = []
    while keys.count < count {
      var key = between(low, high)
      while let found = key, taken.contains(found) { key = between(found, high) }
      guard let key else { return nil }
      keys.append(key)
      low = key
    }
    return keys
  }

  static func precedes(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }
}
