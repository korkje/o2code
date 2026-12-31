import Foundation
import T3Kit

/// The text to paste into a problem report. Only versions, states and counts: no names, addresses,
/// paths, titles or error texts, which can all hold private things.
enum Report {
  /// Programs that say nothing about the person. Any other is "other".
  private static let programs: Set = [
    "node", "claude", "codex", "git", "zsh", "bash", "sh", "fish", "t3", "cursor-agent", "opencode", "grok", "rg", "npm", "pnpm",
    "bun", "python", "python3", "swift", "make", "cargo", "go",
  ]

  static func text(facts: [(String, String)], config: JSON, processes: JSON?, traces: JSON?) -> String {
    var lines = ["o2code diagnostics"]
    lines += facts.map { "\($0.0): \($0.1)" }
    if let version = config["environment"]?["serverVersion"]?.string { lines.append("Server version: \(version)") }
    if let platform = config["environment"]?["platform"], let os = platform["os"]?.string {
      lines.append("Server system: \(os) \(platform["arch"]?.string ?? "")")
    }
    let agents = (config["providers"]?.array ?? []).compactMap { provider -> String? in
      guard let driver = provider["driver"]?.string, provider["installed"]?.bool == true else { return nil }
      return "  \(driver) \(provider["version"]?.string ?? "unknown version"), \(provider["status"]?.string ?? "unknown")"
    }
    if !agents.isEmpty { lines += ["", "Agents"] + agents }
    if let processes {
      lines += ["", "Processes"]
      let list = processes["processes"]?.array ?? []
      lines.append("  \(list.count) running, \(percent(processes["totalCpuPercent"]?.number)) CPU, \(Space.bytes(processes["totalRssBytes"]?.number ?? 0))")
      for process in list.prefix(20) {
        let name = program(process)
        lines.append("  \(programs.contains(name) ? name : "other"), \(percent(process["cpuPercent"]?.number)), \(Space.bytes(process["rssBytes"]?.number ?? 0))")
      }
    }
    if let traces {
      lines += ["", "Traces"]
      let count = { (key: String) in traces[key]?.int ?? 0 }
      lines.append("  \(count("recordCount")) spans, \(count("failureCount")) failed, \(count("slowSpanCount")) slow, \(count("parseErrorCount")) unreadable")
      for (level, number) in (traces["logLevelCounts"]?.object ?? [:]).sorted(by: { $0.key < $1.key }) {
        lines.append("  Log \(level): \(number.int ?? 0)")
      }
    }
    return lines.joined(separator: "\n") + "\n"
  }

  private static func percent(_ value: Double?) -> String { String(format: "%.1f%%", value ?? 0) }

  /// The server's name for a process, else the file its command runs.
  static func program(_ process: JSON) -> String {
    if let name = process["name"]?.string { return name }
    let command = process["command"]?.string ?? ""
    let first = command.split(whereSeparator: \.isWhitespace).first.map { $0.trimmingCharacters(in: ["\"", "'"]) } ?? command
    return first.split { $0 == "/" || $0 == "\\" }.last.map(String.init) ?? first
  }

  /// T3's way of writing a length of time (DiagnosticsSettings.logic.ts).
  static func duration(_ milliseconds: Double, locale: Locale) -> String {
    let style = FloatingPointFormatStyle<Double>(locale: locale).grouping(.never)
    let rounded = milliseconds.rounded()
    guard rounded >= 1000 else { return "\(rounded.formatted(style.precision(.fractionLength(0)))) ms" }
    let digits = milliseconds >= 10000 ? 1 : 2
    let scale = digits == 1 ? 10.0 : 100.0
    let seconds = (milliseconds / 1000 * scale).rounded() / scale
    // A fraction of nothing but zeros is left out.
    return "\(seconds.formatted(style.precision(.fractionLength(seconds == seconds.rounded() ? 0 : digits)))) s"
  }
}
