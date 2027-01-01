import Foundation
import T3Kit

/// What a machine runs short of, as its T3 server measures it.
package struct HostPressure: Equatable {
  package enum Kind: String, CaseIterable { case memory, disk, io, cpu }

  /// Only what is severe is worth a warning.
  package let kinds: [Kind]
  /// When each began, where the server says so.
  private let since: [Kind: Double]
  private let freeBytes: Double?

  package init(_ json: JSON) {
    kinds = Kind.allCases.filter { json[$0.rawValue]?.string == "severe" }
    since = Dictionary(uniqueKeysWithValues: Kind.allCases.compactMap { kind in json["severeSince"]?[kind.rawValue]?.number.map { (kind, $0) } })
    freeBytes = json["diskFreeBytes"]?.number
  }

  /// Changes when the problem went away and came back.
  package func episode(of kind: Kind) -> String { since[kind].map { String(Int($0)) } ?? "" }

  package static func title(_ kind: Kind, on name: String) -> String {
    switch kind {
    case .memory: "\(name) is low on memory"
    case .disk: "\(name) is almost out of disk space"
    case .io: "\(name) waits for its disk"
    case .cpu: "\(name) is overloaded"
    }
  }

  package func explanation(_ kind: Kind) -> String {
    switch kind {
    case .memory: "Agents may stop responding while the system frees up memory. Stopping the largest one helps the rest."
    case .disk: (freeBytes.map { Int64($0).formatted(.byteCount(style: .file)) + " left. " } ?? "") + "Agents fail once the disk is full. Remove worktrees you no longer need."
    case .io: "Some tasks are waiting for the disk."
    case .cpu: "Some tasks are waiting for a free processor."
    }
  }
}
