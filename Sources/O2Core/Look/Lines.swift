/// What two versions of a text have in common.
nonisolated package enum Lines {
  /// Where in `new` the lines start that both end with. Nil when they are the same.
  package static func commonEnd(_ old: [UInt16], _ new: [UInt16]) -> Int? {
    var same = 0
    let most = min(old.count, new.count)
    while same < most, old[old.count - 1 - same] == new[new.count - 1 - same] { same += 1 }
    if same == old.count, same == new.count { return nil }
    var start = new.count - same
    // From the start of a whole line.
    while start < new.count, start > 0, new[start - 1] != 10 { start += 1 }
    return start
  }
}
