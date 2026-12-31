import Foundation
import O2Core
import SwiftUI
import T3Kit

/// What the page holds: each server's rows, and what stood in the way of reading them.
@Observable final class IssueList {
  private(set) var pages = [String: IssuePage]()
  private var answers = [String: ListAnswer]()
  private var lists = [String: String]()
  private(set) var failures = [String: String]()
  /// Servers too old to have issues.
  private(set) var outdated = Set<String>()
  private(set) var offline = Set<String>()
  private(set) var loading = true
  private(set) var loadingMore = Set<String>()
  private var order = [String]()

  var held: [(server: String, page: IssuePage)] { order.compactMap { id in pages[id].map { (id, $0) } } }
  var trackers: [Tracker] {
    var seen = [String: Tracker]()
    for (_, page) in held {
      for tracker in page.answer.trackers where seen[tracker.key]?.configured != true { seen[tracker.key] = tracker }
    }
    return seen.values.sorted { $0.key < $1.key }
  }

  static func projects(_ servers: [Server]) -> [ProjectName] {
    servers.flatMap { server in
      server.shell.projects.filter { !$0.isArchived }.map {
        ProjectName(server: server.id, id: $0.id, title: $0.title, path: $0.path, repository: $0.repository)
      }
    }
  }

  /// Reads every server's first page, and as deep again as "Load more" had gone.
  func load(_ filters: Filters, servers: [Server], refresh: Bool) async {
    loading = true
    defer { if !Task.isCancelled { loading = false } }
    order = servers.map(\.id)
    for id in Array(answers.keys) where !order.contains(id) { drop(id) }
    offline = []
    var asks = [(server: Server, input: JSON)]()
    for server in servers {
      let found = await Tracking.shared.readAbilities(of: server)
      if Task.isCancelled { return }
      if server.isOffline && Tracking.shared.madeUp == nil {
        offline.insert(server.id)
        continue
      }
      guard found?.issues != false else {
        outdated.insert(server.id)
        drop(server.id)
        continue
      }
      outdated.remove(server.id)
      let projects = server.shell.projects.filter { !$0.isArchived }.map(\.id)
      guard let input = filters.input(server: server.id, projects: projects) else {
        drop(server.id)
        continue
      }
      let list = input.serialized()
      // Rows of another listing are not shown under these filters while it loads.
      if lists[server.id] != list { drop(server.id) }
      lists[server.id] = list
      asks.append((server, refresh ? input.adding(["refresh": true]) : input))
    }
    // Each server's rows show as they arrive, so a slow one holds up no other.
    let reads = asks.map { server, input in
      Task {
        let result: Fetched
        do { result = .answer(ListAnswer(try await Tracking.shared.call("issues.list", input, on: server), server: server.id)) }
        catch { result = .failure(explain(error)) }
        if Task.isCancelled { return }
        switch result {
        case .answer(let answer):
          answers[server.id] = answer
          failures[server.id] = nil
          hold()
        case .failure(let message): failures[server.id] = message
        }
      }
    }
    await withTaskCancellationHandler {
      for read in reads { await read.value }
    } onCancel: {
      for read in reads { read.cancel() }
    }
    if Task.isCancelled { return }
    for (server, page) in held where page.rereading != nil {
      let source = servers.first { $0.id == server }
      let next = await page.reread { await self.fetch(lists[server] ?? "", cursors: $0, on: source) }
      if Task.isCancelled { return }
      if pages[server]?.rereading?.id == page.rereading?.id { pages[server] = next }
    }
  }

  private func drop(_ server: String) {
    answers[server] = nil
    pages[server] = nil
    lists[server] = nil
    failures[server] = nil
  }

  private func hold() {
    pages = IssuePage.hold(order.compactMap { id in answers[id].map { (id, $0) } }, pages, lists: lists)
  }

  private func fetch(_ list: String, cursors: [String: String], on server: Server?) async -> Fetched {
    do {
      guard let input = try? JSON.parse(list) else { return .failure("Try again.") }
      let answer = try await Tracking.shared.call("issues.list", input.adding(["cursors": .object(cursors.mapValues { JSON($0) })]), on: server)
      return .answer(ListAnswer(answer, server: server?.id ?? ""))
    } catch { return .failure(explain(error)) }
  }

  /// The next page of one tracker, on every server that has more of it.
  func loadMore(_ group: IssueGroup, servers: [Server]) async {
    guard loadingMore.insert(group.id).inserted else { return }
    defer { loadingMore.remove(group.id) }
    for id in group.more {
      guard let page = pages[id], page.rereading == nil else { continue }
      let asked = IssuePage.cursors(page.cursors, host: group.tracker.host)
      let result = await fetch(page.list, cursors: asked, on: servers.first { $0.id == id })
      pages = IssuePage.apply(pages, server: id, from: page, result: result, asked: asked)
    }
  }
}
