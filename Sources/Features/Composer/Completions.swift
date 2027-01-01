import O2Core
import SwiftUI
import T3Kit

/// Gathers the rows for what is being typed: what the app knows at once, then what the server finds.
extension Completion {
  static func items(
    _ trigger: Trigger, colon: Bool, model: AppModel, draft: Draft, partial: ([Completion]) -> Void
  ) async throws -> [Completion] {
    guard let server = model.server else { return [] }
    let query = trigger.query
    let provider = Menus.catalog(draft.provider(model.choice?.agentId), folder: model.folder)
    switch trigger.kind {
    case .slash:
      let after = (model.draft as NSString).substring(from: min(NSMaxRange(trigger.range), model.draft.utf16.count))
      let start = trigger.startsMessage(model.draft as NSString)
      return Menus.slashRows(provider, query: query, .init(
        secret: draft.canStoreSecrets(model), atStart: start, showsSkills: Choices.shared.showsSkillsInSlashMenu, fork: draft.canFork(model), clear: draft.canClear(model), side: draft.canAskAside(model), noSide: draft.noSideReason(model),
        compact: start && after.allSatisfy(\.isWhitespace) && draft.files.isEmpty && model.contexts.isEmpty))
    case .skill:
      return Menus.skillRows(provider, query: query, colon: colon)
    case .path:
      let local = mentions(query, model: model, draft: draft)
      partial(local)
      guard let folder = model.folder, let connection = server.connection else { return local }
      try await Task.sleep(for: .milliseconds(80))
      do {
        let result = try await connection.call(
          "projects.searchEntries", ["cwd": JSON(folder), "query": JSON(query), "limit": 80])
        return local + (result["entries"]?.array ?? []).compactMap { entry in
          guard let path = entry["path"]?.string else { return nil }
          let folder = entry["kind"] == "directory"
          return Completion(
            id: "path:" + path, title: (path as NSString).lastPathComponent, detail: (path as NSString).deletingLastPathComponent,
            icon: folder ? "folder" : "doc", action: .insert(Message.fileLink(path)))
        }
      } catch {
        if local.isEmpty || error is CancellationError { throw error }
        return local
      }
    case .pullRequest:
      guard let project = model.composerProject, model.project(project)?.repository != nil, let connection = server.connection else { return [] }
      var input: [String: JSON] = ["state": "all", "projectId": JSON(project.id), "limit": 99]
      if !query.isEmpty && !query.allSatisfy(\.isNumber) {
        input["query"] = JSON(query)
        try await Task.sleep(for: .milliseconds(180))
      }
      let links = model.selectedThread?.pullRequests ?? []
      let result = try await connection.call("pullRequests.list", .object(input))
      var entries = (result["entries"]?.array ?? []).compactMap(Menus.PullRequest.init)
      let repository = links.first?.repository ?? entries.first?.repository
      if let number = Int(query), number > 0, let repository, !entries.contains(where: { $0.number == number }) {
        try await Task.sleep(for: .milliseconds(180))
        if let detail = try? await connection.call("pullRequests.detail", [
          "projectId": JSON(project.id), "repository": JSON(repository), "number": .number(Double(number)),
        ]), let match = Menus.PullRequest(detail), match.number == number { entries.insert(match, at: 0) }
      }
      let linked = links.compactMap { link -> Menus.PullRequest? in
        if let entry = entries.first(where: { $0.url == link.url }) { return entry }
        guard let title = link.title, let state = link.state else { return nil }
        return Menus.PullRequest(number: link.number, title: title, url: link.url, state: state.rawValue,
          isDraft: link.isDraft, repository: link.repository)
      }
      return Menus.pullRequests(entries, linked: linked, query: query).map { request in
        Completion(
          id: "pr:" + request.url, title: "#\(request.number)", detail: request.title, icon: "arrow.triangle.pull",
          action: .context(Menus.context(request)))
      }
    }
  }

  /// Threads, models and projects that `@` can mention.
  private static func mentions(_ query: String, model: AppModel, draft: Draft) -> [Completion] {
    guard let server = model.server, !query.isEmpty else { return [] }
    var items: [Completion] = []
    if let environment = server.environmentId {
      let candidates = server.shell.listed.filter { !$0.isArchived && !$0.isChild && $0.departure?.state != .departed && $0.id != model.selectedThread?.id }.map {
        Menus.ThreadCandidate(
          id: $0.id, title: $0.title, project: model.project($0.projectRef)?.title ?? "", lastUsed: $0.lastMessageAt)
      }
      items += Menus.threads(candidates, query: query).map { thread in
        let context = DraftContext.thread(thread.id, title: thread.title, environment: environment)
        return Completion(
          id: "thread:" + thread.id, title: context.label, detail: thread.project, icon: "bubble.left", action: .context(context))
      }
    }
    if server.capabilities["peerLinks"]?.bool == true {
      let needle = Search.fold(query)
      items += model.servers.filter { $0.id != server.id && $0.environmentId != nil && $0.environmentId != server.environmentId && Search.fold($0.name).contains(needle) }.map { other in
        Completion(id: "environment:" + other.id, title: other.name, detail: "Machine", icon: other.symbol, action: .context(.machine(other.environmentId ?? "", name: other.name)))
      }
    }
    let models = server.agents.filter(\.isReady).flatMap { agent in agent.models.map { (agent, $0) } }
      .filter { draft.details($0.0.id, $0.1.id)?["isLegacy"]?.bool != true }
    items += Search.mentions(models, query: query) { draft.searchable($0.0, $0.1) }.map { agent, option in
      Completion(
        id: "model:\(agent.id)/\(option.id)", title: option.name, detail: agent.name, icon: "cpu",
        action: .insert("model:\(agent.id)/\(option.id)"))
    }
    items += Menus.projects(server.shell.projects, query: query).map { project in
      Completion(
        id: "project:" + project.id, title: project.title, detail: project.path, icon: "folder.badge.gearshape",
        action: .insert(Message.fileLink(project.path)))
    }
    return items
  }

  /// What the menu says when it has no rows.
  static func nothing(_ trigger: Trigger, _ model: AppModel) -> String {
    switch trigger.kind {
    case .slash: "No matching command."
    case .skill: "No skills found. Try / to browse provider commands."
    case .path: "No matching files or folders."
    case .pullRequest:
      model.project(model.composerProject)?.repository == nil ? "Pull requests are not available for this project."
        : trigger.query.isEmpty ? "No pull requests found in this repository." : "No pull request matches \(trigger.query)."
    }
  }
}

@Observable final class Suggestions {
  var items: [Completion] = []
  var selected = 0
  var status = ""
  var trigger: Trigger?
  var choose: (Int) -> Void = { _ in }
}

struct CompletionList: View {
  static let width: CGFloat = 440
  static func height(_ count: Int) -> CGFloat { CGFloat(max(1, min(count, 8))) * 29 + 14 }

  let menu: Suggestions

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 1) {
          if menu.items.isEmpty {
            Text(menu.status).font(.callout).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal, 8).frame(height: 28)
          }
          ForEach(Array(menu.items.enumerated()), id: \.element.id) { index, item in
            Button { menu.choose(index) } label: {
              HStack {
                Label(item.title, systemImage: item.icon)
                Spacer(minLength: 12)
                Text(item.detail).foregroundStyle(.secondary).font(.callout).truncationMode(.tail)
              }
              .lineLimit(1).padding(.horizontal, 8).frame(height: 28).contentShape(.rect)
              .background(menu.selected == index ? AnyShapeStyle(.selection) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.detail.isEmpty ? item.title : "\(item.title), \(item.detail)")
            .accessibilityAddTraits(index == menu.selected ? .isSelected : [])
            .help(item.detail)
          }
        }.padding(6)
      }
      .onChange(of: menu.selected) { _, value in
        if let item = menu.items[safe: value] { proxy.scrollTo(item.id) }
      }
    }
    .frame(width: Self.width, height: Self.height(menu.items.count))
  }
}
