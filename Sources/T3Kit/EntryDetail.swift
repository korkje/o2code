import Foundation

/// What an opened step shows, from the whole item the server keeps (work-log/itemDetail.ts).
public enum EntryDetail {
  public static func text(_ item: JSON) -> String {
    switch item["type"]?.string {
    case "reasoning": return item["text"]?.string ?? ""
    case "file_change":
      if let diff = item["diffStr"]?.string, !diff.isEmpty { return diff }
      let old = lines(item["oldStr"], "-"), new = lines(item["newStr"], "+")
      return old.isEmpty && new.isEmpty ? "No diff was kept." : (old + new).joined(separator: "\n")
    case "file_search", "web_search":
      let results = (item["results"]?.array ?? []).map { result in
        if let text = result.string { return text }
        let place = (result["path"] ?? result["fileName"])?.string.map { path in result["line"]?.int.map { "\(path):\($0)" } ?? path }
        return [result["title"]?.string, result["url"]?.string, place, result["snippet"]?.string ?? result["text"]?.string]
          .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: "\n")
      }
      return results.isEmpty ? "No results" : results.joined(separator: "\n")
    case "dynamic_tool":
      return [input(item["input"]), output(item["output"])].filter { !$0.isEmpty }.joined(separator: "\n\n")
    default:
      let text = output(item["output"])
      return text.isEmpty ? "No output" : text
    }
  }

  private static func lines(_ text: JSON?, _ mark: String) -> [String] {
    guard let text = text?.string, !text.isEmpty else { return [] }
    return text.split(separator: "\n", omittingEmptySubsequences: false).map { mark + $0 }
  }

  private static func input(_ input: JSON?) -> String {
    guard let fields = input?.object else { return input?.string ?? "" }
    return fields.keys.sorted().map { key in "\(key): \(fields[key]?.string ?? fields[key]?.serialized() ?? "")" }.joined(separator: "\n")
  }

  /// Tools answer with text, with blocks of it, or with anything at all.
  private static func output(_ output: JSON?) -> String {
    guard let output, !output.isNull else { return "" }
    if let text = output.string { return text }
    if let blocks = output.array {
      let texts = blocks.compactMap { $0["text"]?.string ?? $0["content"]?["text"]?.string }
      return texts.isEmpty ? output.serialized() : texts.joined(separator: "\n")
    }
    if let content = output["content"], content.string != nil || content.array != nil { return self.output(content) }
    return output.serialized()
  }
}
