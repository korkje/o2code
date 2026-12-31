import O2Core
import SwiftUI
import T3Kit

struct LinkedRequests: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary
  @State private var links = [JSON]()
  @State private var revision = 0
  @State private var problem: String?
  @State private var input = ""
  @State private var linking = false
  @State private var busy = false
  private var connection: Connection? { model.server(thread.serverId)?.connection }

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Button { linking = true } label: {
        HStack {
          Label("Pull Requests", systemImage: "arrow.triangle.pull")
          Spacer()
          Image(systemName: "plus")
        }
      }.buttonStyle(CardButtonStyle()).help("Link a pull request")
        .popover(isPresented: $linking) {
          VStack(alignment: .leading) {
            Text("Link Pull Request").font(.headline)
            TextField("URL or #number", text: $input).textFieldStyle(.roundedBorder)
            if !input.isEmpty && parsed == nil { Text("Paste the full pull request URL.").font(.caption).foregroundStyle(.secondary) }
            HStack {
              Spacer()
              Button("Cancel") { linking = false }.keyboardShortcut(.cancelAction)
              Button("Link") {
                if let parsed { change(parsed.ref, url: parsed.url) }
              }.keyboardShortcut(.defaultAction).disabled(parsed == nil || busy)
            }
          }.padding().frame(width: 330)
        }
      ForEach(links, id: \.self) { item in
        if let ref = Request(item.adding(["projectId": item["projectId"] ?? JSON(thread.projectId)]), server: thread.serverId) {
          let snapshot = item["snapshot"] ?? .null
          HStack {
            Button { model.show(ref.panel) } label: {
              VStack(alignment: .leading, spacing: 2) {
                Text("\(ref.label)  \(snapshot["title"]?.string ?? ref.repository)").lineLimit(2)
                HStack {
                  Text(snapshot.stateLabel.isEmpty ? ref.host : snapshot.stateLabel)
                  StatusMark(state: snapshot.text("checksState"))
                  StatusMark(state: snapshot.text("reviewDecision"))
                }.font(.caption).foregroundStyle(.secondary)
              }.frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(CardButtonStyle())
            Menu("More", systemImage: "ellipsis") {
              RequestLinks(ref: ref, data: item)
              Button("Unlink") { change(ref, url: nil) }.disabled(busy)
            }.labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize().menuStyle(.borderlessButton)
          }
        }
      }
      if let problem {
        Text(problem).font(.caption)
        Button("Retry") { revision += 1 }.buttonStyle(.link)
      }
    }
    .task(id: connection.map(ObjectIdentifier.init)) {
      revision += 1
      await watch(connection) { revision += 1 }
    }
    .task(id: revision) {
      guard let connection else { problem = "This machine is offline."; return }
      do {
        let response = try await connection.call("orchestration.getThreadProjection", ["threadId": JSON(thread.id), "fields": []])
        try Task.checkCancellation()
        links = Self.visible(response["thread"] ?? .null)
        problem = nil
      } catch { if !Task.isCancelled { problem = explain(error) } }
    }
    .onChange(of: thread) { revision += 1 }
  }

  static func visible(_ thread: JSON) -> [JSON] {
    let links = thread.items("pullRequests")
    var rows = links.filter { $0.text("source") != "stack-dismissed" }
    for key in ["linkedPullRequest", "branchPullRequest"] {
      if let item = thread[key], let url = item["url"]?.string,
        !(links + rows).contains(where: { $0.text("url") == url }) { rows.append(item) }
    }
    return rows
  }

  private var parsed: (ref: Request, url: String)? {
    let repository = model.project(Ref(server: thread.serverId, id: thread.projectId))?.repository
    return Request.named(input, repository: repository, project: thread.projectId, server: thread.serverId)
  }

  private func change(_ ref: Request, url: String?) {
    linking = false
    guard let connection else { problem = "This machine is offline."; return }
    busy = true
    Task {
      defer { busy = false }
      do {
        _ = try await connection.call("orchestration.dispatchCommand", ref.link(thread.id, url: url), limit: .seconds(60))
        input = ""
        revision += 1
      } catch { problem = explain(error) }
    }
  }
}
