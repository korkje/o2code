import O2Core
import SwiftUI
import T3Kit

/// One line in the palette.
struct Choice: Identifiable {
  enum Mark {
    case symbol(String)
    case project(Project)
    case icon(ProjectIcon)
  }

  let id: String
  var title: String
  var detail = ""
  var mark: Mark
  var shortcut = ""
  /// It leads to another step, so the palette stays.
  var keepsOpen = false
  /// What ⌘↩ does while something else is chosen.
  var isSubmit = false
  var run: (AppModel) -> Void
}

struct Group: Identifiable {
  let title: String
  var choices: [Choice]
  var id: String { title.isEmpty ? choices.first?.id ?? "" : title }
}

/// What the palette shows. ⌘K looks through everything, ⌘P only through the files of the project.
@Observable final class Palette {
  static let shared = Palette()

  enum Mode { case everything, files, steps }
  var mode: Mode?
  var query = "" { didSet { if query != oldValue { selected = nil } } }
  /// The chosen line. Nil means the first.
  var selected: Choice.ID?
  /// The steps opened on the way, each with what was typed there.
  var steps: [(step: Step, query: String)] = []
  var beforeSteps: String?
  /// The folders of the path in the field.
  var entries: [String] = []
  /// What the machine of the step offers.
  var facts: (newProjectsRoot: String?, sources: [CloneSource])?
  var isBusy = false
  var clone: Cloning?
  @ObservationIgnored var following: Task<Void, Never>?

  struct Found: Equatable {
    var thread: Ref
    var snippet: String
    var quality: Double
  }
  private(set) var messages: [Found] = []
  private(set) var files: [String] = []
  private(set) var isSearching = false
  var problem: String?

  func toggle(_ mode: Mode) {
    let same = self.mode == mode
    self.mode = same ? nil : mode
    (query, selected, messages, files, problem) = ("", nil, [], [], nil)
    (steps, beforeSteps, entries, facts, isBusy) = ([], nil, [], nil, false)
  }

  func close() { if let mode { toggle(mode) } }

  /// `>` leaves only commands, as in T3 Code.
  var onlyCommands: Bool { mode == .everything && query.hasPrefix(">") }
  var term: String { (onlyCommands ? String(query.dropFirst()) : query).trimmingCharacters(in: .whitespaces) }

  // MARK: Lines

  func groups(_ model: AppModel) -> [Group] {
    guard let mode else { return [] }
    if mode == .steps { return stepGroups(model) }
    if mode == .files { return [Group(title: "Files", choices: files.map { file($0) })].filter { !$0.choices.isEmpty } }
    let ranking = Ranking(term)
    var groups: [(group: Group, best: Double)] = []
    func add(_ title: String, _ all: [(Choice, Double)], limit: Int) {
      let sorted = all.enumerated().sorted { ($0.element.1, -$0.offset) > ($1.element.1, -$1.offset) }.prefix(limit).map(\.element)
      if let first = sorted.first { groups.append((Group(title: title, choices: sorted.map(\.0)), first.1)) }
    }

    var recent: [Choice] = []
    if !onlyCommands {
      let threads = model.servers.flatMap(\.shell.listed).filter { !$0.isChild && $0.departure?.state != .departed }.sorted { $0.activityAt > $1.activityAt }
      if ranking.isEmpty {
        recent = threads.filter { $0.ref != model.selectedThread?.ref }.prefix(12).map { thread($0, model) }
      } else {
        add("Threads", threads.compactMap { item in
          ranking.score(item.title, more: [model.project(item.projectRef)?.title, item.branch].compactMap { $0 }).map { (thread(item, model), $0) }
        }, limit: 8)
      }
    }
    let commands = Extensions.app.commands.filter { $0.isAvailable(model) && !$0.id.hasPrefix("thread.jump.") && !["commandPalette.toggle", "thread.undo"].contains($0.id) }
    if !ranking.isEmpty || onlyCommands {
      add("Commands", commands.compactMap { command in
        let title = command.title(model)
        return ranking.score(title, more: [command.id.replacing(".", with: " ")]).map { (self.command(command, title, model), $0) }
      }, limit: onlyCommands ? 60 : 6)
    } else {
      // T3's order: what to do first, then the threads used last.
      let first = [
        "chat.newLocal", "chat.new", "chat.newWithoutProject", "project.add", "filePicker.toggle", "projectSearch.toggle", "pullRequests.open", "issues.open",
        "workflows.open", "usage.open", "settings.open",
      ]
      add("Commands", first.compactMap { id in commands.first { $0.id == id } }.map { (command($0, $0.title(model), model), 0) }, limit: first.count)
      if !recent.isEmpty { groups.append((Group(title: "Recent Threads", choices: recent), 0)) }
    }
    if !onlyCommands {
      if !ranking.isEmpty {
        add("Projects", model.projects.filter { !$0.isScratch }.compactMap { project in
          ranking.score(project.title, more: [project.path]).map { score in
            var choice = self.project(project, model)
            choice.run = { [weak self] in self?.open(project.ref, $0) }
            return (choice, score)
          }
        }, limit: 4)
        add("Settings", settings(ranking), limit: 6)
      }
    }
    // What fits best stands first; without a query the order is as written.
    var out = ranking.isEmpty ? groups.map(\.group) : groups.enumerated().sorted { ($0.element.best, -$0.offset) > ($1.element.best, -$1.offset) }.map(\.element.group)
    let shown = Set(out.flatMap(\.choices).map(\.id))
    let inMessages = messages.compactMap { found -> Choice? in
      guard let summary = model.server(found.thread.server)?.shell.threads[found.thread.id] else { return nil }
      var choice = thread(summary, model)
      choice.detail = found.snippet.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      return shown.contains(choice.id) ? nil : choice
    }
    if !onlyCommands, !inMessages.isEmpty { out.append(Group(title: "In Messages", choices: Array(inMessages.prefix(8)))) }
    return out
  }

  private func thread(_ thread: ThreadSummary, _ model: AppModel) -> Choice {
    let project = model.project(thread.projectRef)
    let machine = model.servers.count > 1 ? model.server(thread.serverId)?.name : nil
    return Choice(
      id: "thread \(thread.serverId) \(thread.id)", title: thread.title, detail: [project?.title, machine].compactMap { $0 }.joined(separator: " · "),
      mark: project.map(Choice.Mark.project) ?? .symbol("bubble.left")) { $0.destination = .thread(thread.ref) }
  }

  /// The panes, and each setting by name, which its pane then brings into view.
  private func settings(_ ranking: Ranking) -> [(Choice, Double)] {
    let panes = Extensions.app.settings
    let found: [(Choice, Double)] = panes.compactMap { pane in
      ranking.score(pane.title, more: ["settings"]).map { score in
        (Choice(id: "pane \(pane.id)", title: pane.title, detail: "Settings", mark: .symbol(pane.symbol)) { $0.settingsPane = pane.id; $0.destination = .settings }, score)
      }
    }
    // Keys are commands, which are found as such.
    return found + Extensions.app.settingsEntries.filter { entry in !entry.id.hasPrefix("command ") && !panes.contains { $0.title == entry.title } }.compactMap { entry in
      guard let pane = panes.first(where: { $0.id == entry.pane }), let score = ranking.score(entry.title, more: [entry.terms]) else { return nil }
      return (Choice(id: "setting \(entry.id)", title: entry.title, detail: pane.title, mark: .symbol(pane.symbol)) {
        ($0.foundSetting, $0.settingsPane, $0.destination) = (entry.id, entry.pane, .settings)
      }, score)
    }
  }

  func project(_ project: Project, _ model: AppModel) -> Choice {
    let machine = model.servers.count > 1 ? model.server(project.serverId)?.name : nil
    return Choice(id: "project \(project.serverId) \(project.id)", title: project.title, detail: machine ?? "", mark: .project(project)) { $0.chose(project.ref) }
  }

  func command(_ command: AppCommand, _ title: String, _ model: AppModel) -> Choice {
    Choice(id: "command \(command.id)", title: title, mark: .symbol(command.symbol ?? "command"), shortcut: Self.shown(model.shortcuts[command.id])) { command.run($0) }
  }

  private func file(_ path: String) -> Choice {
    let name = path.split(separator: "/").last.map(String.init) ?? path
    let folder = path.dropLast(name.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    return Choice(id: "file \(path)", title: name, detail: folder, mark: .symbol("doc.text")) { $0.show(Panel(.file, path, title: name)) }
  }

  static func shown(_ shortcut: AppCommand.Shortcut?) -> String {
    guard let shortcut else { return "" }
    let marks: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
    let named = ["\r": "↩", "\u{1B}": "⎋", "\t": "⇥", "\u{8}": "⌫"]
    return marks.filter { shortcut.modifiers.contains($0.0) }.map(\.1).joined() + (named[shortcut.key] ?? shortcut.key.uppercased())
  }

  // MARK: Asking the servers

  func search(_ model: AppModel) async {
    if mode == .steps { return await load(model) }
    let term = term
    problem = nil
    if mode == .files {
      guard let folder = model.folder, let connection = model.server?.connection else { files = []; return }
      // The first list comes at once, later ones when the typing rests.
      if !term.isEmpty { try? await Task.sleep(for: .milliseconds(80)) }
      guard !Task.isCancelled else { return }
      isSearching = true
      defer { isSearching = false }
      do {
        let reply = try await connection.call("projects.searchEntries", ["cwd": .string(folder), "query": .string(String(term.prefix(256))), "limit": 60, "kind": "file"])
        guard !Task.isCancelled else { return }
        files = (reply["entries"]?.array ?? []).compactMap { $0["path"]?.string }
      } catch {
        if !Task.isCancelled { (files, problem) = ([], error.localizedDescription) }
      }
      return
    }
    guard mode == .everything, !onlyCommands, term.count >= 2 else { messages = []; return }
    try? await Task.sleep(for: .milliseconds(200))
    guard !Task.isCancelled else { return }
    isSearching = true
    defer { isSearching = false }
    let asked = model.servers.compactMap { server in server.connection.map { (server.id, $0) } }
    let found = await withTaskGroup(of: [Found].self) { group in
      for (id, connection) in asked {
        group.addTask {
          let reply = try? await connection.call("orchestration.searchThreads", ["query": .string(String(term.prefix(200))), "limit": 20])
          return await Self.read(reply, server: id)
        }
      }
      var found: [Found] = []
      for await part in group { found += part }
      return found
    }
    if !Task.isCancelled { messages = found.sorted { $0.quality > $1.quality } }
  }

  static func read(_ reply: JSON?, server: String) -> [Found] {
    (reply?["matches"]?.array ?? []).compactMap { match in
      guard let id = match["threadId"]?.string else { return nil }
      return Found(thread: Ref(server: server, id: id), snippet: match["snippet"]?.string ?? "", quality: match["quality"]?.number ?? 0)
    }
  }
}
