import Foundation
import T3Kit

/// The rules for MCP apps (T3's packages/shared/src/mcpApp.ts and client-runtime/src/mcpApps/host.ts).
nonisolated enum App {
  static let protocolVersion = "2026-01-26"
  static let minHeight = 80.0
  static let defaultHeight = 320.0
  static let maxHeight = 2000.0
  static let maxDownload = 25 * 1024 * 1024
  private static let maxName = 256
  private static let maxURI = 4096
  private static let maxDomains = 32

  struct Reference: Equatable, Sendable {
    var attachmentId: String
    var server: String
    var tool: String
    var resourceUri: String
    /// Declared origins by T3's names, and only those that can't widen the policy.
    var csp: [String: [String]] = [:]
    var permissions: [String] = []
    var prefersBorder: Bool?

    init?(_ json: JSON?) {
      func name(_ key: String) -> String? {
        guard let value = json?[key]?.string, !value.trimmingCharacters(in: .whitespaces).isEmpty, value.utf16.count <= App.maxName else { return nil }
        return value
      }
      guard let attachmentId = name("attachmentId"), let server = name("server"), let tool = name("tool"),
        let uri = json?["resourceUri"]?.string, uri.utf16.count <= App.maxURI, uri.hasPrefix("ui://")
      else { return nil }
      self.attachmentId = attachmentId
      self.server = server
      self.tool = tool
      resourceUri = uri
      csp = App.domains(json?["csp"])
      permissions = ["camera", "microphone", "geolocation", "clipboardWrite"].filter { json?["permissions"]?[$0]?.object != nil }
      prefersBorder = json?["prefersBorder"]?.bool
    }

    /// Whether a tool row of this name may show this app. A tool can only show an app of its own
    /// server, or it could pass for another one and use its tools.
    func belongs(to toolName: String) -> Bool {
      func part(_ name: String) -> String { name.replacing(/[^a-zA-Z0-9_\-]/, with: "_") }
      var from = part(server)
      // Claude Code also squeezes the underscores in the names of its claude.ai connectors.
      if server.hasPrefix("claude.ai ") { from = from.split(separator: "_").joined(separator: "_") }
      return toolName == "\(server).\(tool)" || toolName == "mcp__\(from)__\(part(tool))"
    }

    /// The frame's `allow` attribute.
    var allow: String { permissions.map { $0 == "clipboardWrite" ? "clipboard-write" : $0 }.joined(separator: "; ") }

    var fileName: String {
      let name = String(tool.replacing(/[^A-Za-z0-9_.\-]+/, with: "-").prefix(80))
      return (name.isEmpty ? "app" : name) + ".html"
    }
  }

  static func domains(_ csp: JSON?) -> [String: [String]] {
    var result: [String: [String]] = [:]
    for key in ["connectDomains", "resourceDomains", "frameDomains", "baseUriDomains"] {
      let domains = (csp?[key]?.array ?? []).compactMap(\.string).filter {
        $0.utf16.count <= maxName && $0.wholeMatch(of: /(?i)(https?|wss?):\/\/(\*\.)?[a-z0-9\-]+(\.[a-z0-9\-]+)*(:\d{1,5})?/) != nil
      }
      if !domains.isEmpty { result[key] = Array(domains.prefix(maxDomains)) }
    }
    return result
  }

  static func clampHeight(_ height: Double) -> Double {
    height.isFinite ? min(maxHeight, max(minHeight, height)).rounded() : defaultHeight
  }

  // MARK: Results

  private static let blockFields = ["text": ["text"], "image": ["data", "mimeType"], "audio": ["data", "mimeType"], "resource_link": ["uri", "name"]]

  private static func isBlock(_ block: JSON) -> Bool {
    guard let type = block["type"]?.string else { return false }
    if type == "resource" {
      let resource = block["resource"]
      return resource?["uri"]?.string != nil && (resource?["text"]?.string != nil || resource?["blob"]?.string != nil)
    }
    guard let fields = blockFields[type] else { return false }
    return fields.allSatisfy { block[$0]?.string != nil }
  }

  /// The MCP Apps library refuses a whole result over one field it does not accept, such as a null.
  static func normalize(_ result: JSON) -> JSON {
    var out: [String: JSON] = ["content": .array((result["content"]?.array ?? []).filter(isBlock))]
    if let structured = result["structuredContent"], structured.object != nil { out["structuredContent"] = structured }
    if result["isError"]?.bool == true { out["isError"] = true }
    if let meta = result["_meta"], meta.object != nil { out["_meta"] = meta }
    return .object(out)
  }

  static func bytes(_ content: JSON?) -> Data? {
    if let text = content?["text"]?.string { return Data(text.utf8) }
    return content?["blob"]?.string.flatMap { Data(base64Encoded: $0) }
  }

  // MARK: Downloads

  struct Download: Equatable {
    var name: String
    var mimeType: String?
    /// The bytes came with the request.
    var data: Data?
    /// Or they are read from the app's server.
    var uri: String?
  }

  static func downloadName(_ uri: String?, _ name: String?) -> String {
    var raw = name?.trimmingCharacters(in: .whitespaces).isEmpty == false ? name! : ""
    if raw.isEmpty {
      raw = uri?.split(separator: /[?#]/, maxSplits: 1, omittingEmptySubsequences: false).first?.split(separator: "/").last.map(String.init) ?? "download"
    }
    var safe = ""
    for character in raw {
      let bad = "\\/:*?\"<>|".contains(character) || character.unicodeScalars.contains { $0.value < 32 }
      let next = bad ? "-" : String(character)
      if safe.utf16.count + next.utf16.count > 200 { break }
      safe += next
    }
    return safe.isEmpty ? "download" : safe
  }

  static func downloads(_ contents: JSON?) -> [Download]? {
    guard let list = contents?.array, !list.isEmpty else { return nil }
    var files: [Download] = []
    for entry in list {
      if entry["type"]?.string == "resource", let resource = entry["resource"], resource.object != nil {
        guard let data = bytes(resource) else { return nil }
        files.append(.init(name: downloadName(resource["uri"]?.string, resource["name"]?.string), mimeType: resource["mimeType"]?.string, data: data))
      } else if entry["type"]?.string == "resource_link", let uri = entry["uri"]?.string {
        files.append(.init(name: downloadName(uri, entry["name"]?.string), mimeType: entry["mimeType"]?.string, uri: uri))
      } else {
        return nil
      }
    }
    return files
  }

  /// T3's theme under the names MCP apps read.
  static func styleVariables(_ theme: [String: String]) -> [String: String] {
    let pairs = [
      ("--color-background-primary", "--background"), ("--color-background-secondary", "--card"), ("--color-background-tertiary", "--muted"),
      ("--color-background-inverse", "--foreground"), ("--color-background-info", "--info"), ("--color-background-danger", "--destructive-surface"),
      ("--color-background-warning", "--warning-surface"), ("--color-text-primary", "--foreground"), ("--color-text-secondary", "--muted-foreground"),
      ("--color-text-tertiary", "--muted-foreground"), ("--color-text-inverse", "--background"), ("--color-text-info", "--info-foreground"),
      ("--color-text-danger", "--destructive-foreground"), ("--color-text-success", "--success-foreground"),
      ("--color-text-warning", "--warning-foreground"), ("--color-border-primary", "--border"), ("--color-border-secondary", "--input"),
      ("--color-border-danger", "--destructive"), ("--color-ring-primary", "--ring"), ("--font-sans", "--font-sans"), ("--font-mono", "--font-mono"),
      ("--border-radius-md", "--radius"),
    ]
    var out: [String: String] = [:]
    for (name, source) in pairs where theme[source]?.isEmpty == false { out[name] = theme[source] }
    return out
  }
}
