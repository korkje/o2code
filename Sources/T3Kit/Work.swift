import Foundation

/// What an entry says about a step of an agent's work, in T3 Code's words (work-log/presentation.ts).
public struct Work: Equatable, Sendable {
  public enum Action: Equatable, Hashable, Sendable {
    case command, edit, read, fileSearch, codeSearch, webSearch, browser, device, other, thought
    /// One of T3 Code's own tools, by the kind it is counted as.
    case t3(String)
    /// A service an agent was connected to, by name.
    case service(String, isIntegration: Bool)
  }

  public enum Symbol: Equatable, Sendable { case thought, command, edit, read, search, web, browser, device, pullRequest, t3, code, computer, tool, mixed }

  public var action: Action
  public var symbol: Symbol
  /// On its own line: what it did, or is doing.
  public var label: String
  /// While it is the step the agent is at.
  public var live: String
  /// The files it changed or read.
  public var files: [String] = []
  /// A picture the agent looked at.
  public var image: String?
  /// What is counted, when several steps can be about the same thing.
  var subject: String?
  public var failed = false
  /// Stopped or declined steps neither worked nor failed.
  var isDone = true

  /// Nil for what is not a step: a message, an error, a question.
  init?(_ json: JSON, type: String, status: String) {
    let isRunning = status == "running" || status == "pending"
    let stopped = ["interrupted", "cancelled"].contains(status)
    (action, symbol, label, live) = (.other, .tool, "", "")
    failed = status == "failed"
    isDone = status == "completed"
    func told(_ label: String) -> String {
      if stopped { return "Stopped · \(label)" }
      if isRunning { return "Running · \(label)" }
      return failed ? "Failed · \(label)" : label
    }
    switch type {
    case "reasoning":
      let text = json["text"]?.string ?? ""
      (action, symbol, live) = (.thought, .thought, isRunning ? "Thinking" : "Thought")
      label = Thought.line(text)
      if label.isEmpty { label = "Thought" }
    case "command_execution":
      (action, symbol) = (.command, .command)
      // The server also guesses from words in the output (`outputIndicatesFailure`), which takes a search
      // that prints "no such file" for a failure. An agent that knows better says so in the status.
      if let code = json["exitCode"]?.int { failed = code != 0 }
      let command = Entry.unwrapShell(json["input"]?.string ?? "")
      let verb = isRunning ? "Running" : failed ? "Failed" : stopped ? "Stopped" : "Ran"
      if let words = json["description"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty {
        label = told(words)
        live = label
      } else {
        label = command.isEmpty ? "\(verb) command" : command.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        live = "\(verb) \(Program.name(in: command) ?? "command")"
      }
    case "file_change":
      (action, symbol) = (.edit, .edit)
      let changes = json["changes"]?.array ?? []
      files = changes.compactMap { $0["path"]?.string }
      if files.isEmpty, let name = json["fileName"]?.string { files = [name] }
      let operation = changes.isEmpty ? json["operation"]?.string : changes.count == 1 ? changes[0]["operation"]?.string : nil
      let creates = ["add", "added", "create"].contains(operation ?? "")
      let edits = ["modify", "modified", "update", "edit"].contains(operation ?? "")
      if files.count > 1 {
        label = "\(files[0]) +\(files.count - 1) more"
      } else if let file = files.first, creates || edits {
        label = failed ? "Failed to \(creates ? "create" : "edit") \(file)"
          : stopped ? "Stopped · \(file)" : "\(creates ? isRunning ? "Creating" : "Created" : isRunning ? "Editing" : "Edited") \(file)"
      } else {
        label = files.first ?? "Changed files"
      }
      live = label
    case "file_search":
      let pattern = json["pattern"]?.string ?? ""
      let title = json["title"]?.string
      label = title ?? (pattern.isEmpty ? "Searched files" : "Searched \(pattern)")
      let isGlob = !pattern.isEmpty && title.map { $0 == "Searched files \(pattern)" || $0.hasPrefix("Searched files \(pattern) in ") } == true
      (action, symbol, live) = (isGlob ? .fileSearch : .codeSearch, .search, label)
    case "web_search":
      let title = json["title"]?.string
      let isCode = title?.localizedCaseInsensitiveContains("grep") == true
      let patterns = (json["patterns"]?.array ?? []).compactMap(\.string).joined(separator: ", ")
      label = patterns.isEmpty ? title ?? "Web search" : "Searched \(patterns)"
      (action, symbol, live) = (isCode ? .codeSearch : .webSearch, isCode ? .search : .web, label)
    case "dynamic_tool":
      let name = json["toolName"]?.string ?? json["title"]?.string ?? "Tool"
      let input = json["input"]
      if json["output"]?["isError"]?.bool == true || json["output"]?["is_error"]?.bool == true { failed = true }
      image = json["viewedImagePath"]?.string
      if let tool = T3Tool.find(name, input: input) {
        action = .t3(tool.kind)
        symbol = ["browser": .browser, "device": .device, "pull-request": .pullRequest][tool.symbol] ?? .t3
        label = isRunning ? "\(tool.running) \(tool.detail)" : failed ? "Failed to \(tool.action.lowercased()) \(tool.detail)"
          : stopped ? "Stopped \(tool.running.lowercased()) \(tool.detail)" : "\(tool.completed) \(tool.detail)"
        subject = input?["threadId"]?.string ?? input?["projectId"]?.string
        live = label
        break
      }
      let token = name.lowercased().filter { $0.isLetter || $0.isNumber }
      let isRepl = ["js", "cua_repl.js", "node_repl.js"].contains(name)
      let path = ["file_path", "filePath", "path", "target_file"].lazy.compactMap { input?[$0]?.string }.first
      if let source = json["toolSource"], let service = source["name"]?.string {
        action = .service(service, isIntegration: source["kind"]?.string == "integration")
        symbol = source["kind"]?.string == "browser" ? .browser : source["kind"]?.string == "computer" ? .computer : .tool
      } else if token == "read" || token == "readfile" || image != nil {
        (action, symbol) = (.read, .read)
        files = (path ?? image).map { [$0] } ?? []
      } else if ["grep", "glob", "find", "rg", "ls"].contains(token) {
        (action, symbol) = (.codeSearch, .search)
      } else if ["bash", "shell", "terminal"].contains(token) {
        (action, symbol) = (.command, .command)
      } else {
        (action, symbol) = (.other, isRepl ? .code : .tool)
      }
      if isRepl {
        label = input?["title"]?.string ?? json["title"]?.string.flatMap { $0.lowercased() == "js" || $0 == name ? nil : $0 } ?? "Run JavaScript"
      } else if name == "Skill", let skill = input?["skill"]?.string {
        label = "Skill: \(skill)"
      } else if action == .read, let file = files.first {
        label = "Read \(file)"
      } else if action == .codeSearch {
        let query = ["pattern", "query", "regex", "glob"].lazy.compactMap { input?[$0]?.string }.first
        let place = path.map { ($0 as NSString).lastPathComponent }
        label = "Searched" + (query.map { " \($0)" } ?? " files") + (place.map { " in \($0)" } ?? "")
      } else {
        let said = json["title"]?.string ?? name
        label = Entry.toolDetail(input).map { "\(said): \($0)" } ?? said
      }
      label = label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      live = label
    default: return nil
    }
  }

  /// A file's path is long enough without the folder the thread works in.
  public static func short(_ label: String, in folder: String?) -> String {
    guard let folder, !folder.isEmpty else { return label }
    return label.replacing(folder + "/", with: "")
  }

  // MARK: Several steps in a line

  /// "Ran 4 commands and read 1 file".
  public static func summary(_ steps: [Work]) -> String {
    let told = steps.filter { $0.action != .thought }
    if told.isEmpty { return steps.count == 1 ? "Thought" : "Thought (×\(steps.count))" }
    var services: [(name: String, isIntegration: Bool)] = []
    var groups: [(action: Action, steps: [Work])] = []
    var counted = 0
    for step in told {
      if case .service(let name, let isIntegration) = step.action {
        counted += 1
        if !services.contains(where: { $0.name == name }) { services.append((name, isIntegration)) }
      } else if let index = groups.firstIndex(where: { $0.action == step.action }) {
        groups[index].steps.append(step)
      } else {
        groups.append((step.action, [step]))
      }
    }
    // The two that say most, in the order they came.
    let chosen = groups.indices.sorted { (rank(groups[$0].action), $0) < (rank(groups[$1].action), $1) }.prefix(2).sorted()
    var parts = chosen.map { count(groups[$0].action, groups[$0].steps) }
    if !services.isEmpty {
      let names = list(services.map(\.name))
      let suffix = services.allSatisfy(\.isIntegration) ? services.count == 1 ? " integration" : " integrations" : ""
      parts.insert("Used \(names)\(suffix)", at: 0)
    }
    let left = told.count - counted - chosen.reduce(0) { $0 + groups[$1].steps.count }
    if left > 0 { parts.append("Performed \(left) other action\(left == 1 ? "" : "s")") }
    return list(parts.enumerated().map { $0 == 0 ? $1 : $1.prefix(1).lowercased() + $1.dropFirst() })
  }

  /// The symbol all of them share, or the one for a mix.
  public static func symbol(_ steps: [Work]) -> Symbol {
    let told = steps.filter { $0.action != .thought }
    guard let first = told.first else { return .thought }
    return told.allSatisfy { $0.symbol == first.symbol } ? first.symbol : .mixed
  }

  private static func list(_ parts: [String]) -> String {
    parts.count < 3 ? parts.joined(separator: " and ") : parts.dropLast().joined(separator: ", ") + ", and " + parts.last!
  }

  private static let watching: Set<String> = [
    "capabilities", "task-status", "schedule-list", "thread-list", "thread-read", "thread-wait", "thread-configuration", "thread-search",
    "thread-transfers", "queue-list", "queue-read", "question-list", "question-read", "secret-request", "worktree-list", "worktree-status",
    "project-list", "project-read", "environment-read", "environment-links", "environment-link", "environment-unlink", "theme-read",
    "widget-list", "mcp-server-list", "browser", "device", "html-preview", "html-render", "send-to-user", "feedback",
  ]

  private static func rank(_ action: Action) -> Int {
    switch action {
    case .command, .edit: 0
    case .other, .t3("tool-search"): 2
    // Everything about issues and pull requests counts as looking, as in T3 Code.
    case .t3(let kind): watching.contains(kind) || kind.hasSuffix("-pr") || kind.hasSuffix("-prs") || kind.contains("issue") || kind.hasPrefix("ci-") || kind.contains("-pr-") ? 1 : 0
    default: 1
    }
  }

  private static func count(_ action: Action, _ steps: [Work]) -> String {
    func files() -> Int { Set(steps.flatMap(\.files)).count + steps.count { $0.files.isEmpty } }
    func times(_ count: Int) -> String { "\(count) time\(count == 1 ? "" : "s")" }
    func several(_ count: Int, _ one: String) -> String { "\(count) \(one)\(count == 1 ? "" : "s")" }
    let all = steps.count
    switch action {
    case .command: return "Ran \(several(all, "command"))"
    case .edit: return "Changed \(several(files(), "file"))"
    case .read: return "Read \(several(files(), "file"))"
    case .fileSearch: return "Searched files"
    case .codeSearch: return "Searched code \(times(all))"
    case .webSearch: return "Searched the web \(times(all))"
    case .browser: return "Used browser \(times(all))"
    case .device: return "Used device controls \(times(all))"
    case .other, .service, .thought: return "Used \(several(all, "tool"))"
    case .t3(let kind):
      let worked = steps.filter { $0.isDone && !$0.failed }
      let told = worked.isEmpty ? steps : worked
      let isBySubject = ["thread-read", "thread-wait", "thread-update", "thread-interrupt", "project-read", "project-update"].contains(kind)
      let count = isBySubject ? Set(told.compactMap(\.subject)).count + told.count { $0.subject == nil } : told.count
      return T3Tool.count(kind, count, worked: !worked.isEmpty) ?? "Used \(several(count, "tool"))"
    }
  }
}

/// One of T3 Code's own tools, which agents know under several names.
struct T3Tool: Sendable {
  let action: String, running: String, completed: String, detail: String, kind: String, symbol: String

  private static func rows(_ table: String) -> [(String, [String])] {
    table.split(separator: "\n").map { line in
      let parts = line.split(separator: "|").map(String.init)
      return (parts[0], Array(parts.dropFirst()))
    }
  }

  private static let all = Dictionary(uniqueKeysWithValues: rows(T3Tools.names).map {
    ($0, T3Tool(action: $1[0], running: $1[1], completed: $1[2], detail: $1[3], kind: $1[4], symbol: $1[5]))
  })
  private static let counts = Dictionary(uniqueKeysWithValues: rows(T3Tools.counts))

  static func count(_ kind: String, _ count: Int, worked: Bool) -> String? {
    counts[kind]?[(worked ? 0 : 2) + (count == 1 ? 0 : 1)].replacing("#", with: "\(count)")
  }

  static func find(_ name: String, input: JSON?) -> T3Tool? {
    guard let id = id(name) else { return nil }
    // Some tools do several things. The action says which.
    guard let action = input?["action"]?.string else { return all[id] }
    let inner = switch id {
    case "preview_act": "preview_\(action)"
    case "t3_queue": "t3_queue_\(action)"
    case "t3_pending_request": "t3_pending_request_\(action)"
    case "t3_thread_transfer": ["fork": "t3_thread_fork", "merge_back": "t3_thread_merge_back", "status": "t3_thread_transfers"][action] ?? id
    default: id
    }
    return all[inner] ?? all[id]
  }

  private static func id(_ name: String) -> String? {
    let prefixes = ["mcp__t3-code__", "mcp__t3_code__", "mcp__t3code__", "mcp__t3-code-direct__", "mcp__t3_code_direct__", "t3-code-direct", "t3_code_direct", "t3-code", "t3_code", "t3code"]
    guard let prefix = prefixes.first(where: { name.lowercased().hasPrefix($0) }) else { return all[name] == nil ? nil : name }
    let rest = name.dropFirst(prefix.count).drop { "._:/ ·-".contains($0) }
    return all[String(rest)] == nil ? nil : String(rest)
  }
}

/// The program a shell command is about, without what only prepares for it.
enum Program {
  static func name(in command: String) -> String? {
    for part in command.split(whereSeparator: { ";\n".contains($0) }).flatMap({ $0.components(separatedBy: "&&") }) {
      var words = part.split(whereSeparator: \.isWhitespace).map(String.init)[...]
      while let word = words.first {
        let name = (word as NSString).lastPathComponent
        if word.hasPrefix("#") { words = []; break }
        if word.wholeMatch(of: /\w+=\S*/) != nil {
          // What an assignment runs says more than what comes after it, but not in one word.
          if word.contains("$(") || word.contains("`") { return nil }
          words.removeFirst()
        } else if ["sudo", "env", "time", "nice", "nohup", "timeout", "gtimeout", "command", "exec", "!", "if", "then", "do", "while", "("].contains(name) {
          words.removeFirst()
          while let next = words.first, next.hasPrefix("-") || next.first?.isNumber == true { words.removeFirst() }
        } else if ["cd", "source", ".", "export", "set", "pushd", "popd", "mkdir", "true", ":"].contains(name) {
          words = []
        } else if ["for", "case", "{", "[", "[["].contains(name) || name.contains("$") {
          return nil
        } else {
          let plain = name.trimmingCharacters(in: .init(charactersIn: "\"'()"))
          return plain.isEmpty ? nil : plain
        }
      }
    }
    return nil
  }
}

/// A thought in a line.
public enum Thought {
  /// Without the marks that would only matter if it were set as Markdown.
  static func line(_ text: String) -> String {
    plain(String(text.prefix(2000))).split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  /// What an agent thinks right now: its newest heading, or else the first sentence.
  public static func now(_ text: String) -> String {
    let heading = text.hasPrefix("**") ? text.matches(of: /(?:^|\n)\*\*([^*\r\n]+)\*\*[ \t]*(?=\r?\n|$)/).last.map { String($0.1) } : nil
    if let heading { return line(heading) }
    let line = line(text)
    guard let end = line.firstMatch(of: /[.?!]["'”’)]?(?=\s)|[。！？]/) else { return line }
    return String(line[..<end.range.upperBound])
  }

  private static func plain(_ text: String) -> String {
    text.replacing(/!?\[([^\]]*)\]\([^)]*\)/) { $0.1 }
      .replacing(/(^|\n)[ \t]*(?:#{1,6}|[-*+]|\d+\.)[ \t]+/) { $0.1 }
      .replacing("**", with: "").replacing("`", with: "")
      .replacing(/(^|[^\w*])\*([^*\s][^*\n]*)\*/) { "\($0.1)\($0.2)" }
  }
}
