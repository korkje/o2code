import Foundation
import O2Core
import Observation

/// A page opened before.
struct Visit: Codable, Equatable, Identifiable {
  var url: String
  var at: Date
  var title: String?
  var id: String { url }
}

/// The pages opened per project, newest first, with T3's limits and its idea of the same page
/// (apps/web/src/browserHistoryStore.ts).
@Observable final class History {
  static let shared = History()
  static let entryLimit = 50
  static let projectLimit = 20
  private static let key = "browser.history"

  private(set) var projects: [String: [Visit]] = [:]

  private init() {
    guard !AppModel.isStudio, let data = UserDefaults.standard.data(forKey: Self.key) else { return }
    projects = (try? JSONDecoder().decode([String: [Visit]].self, from: data)) ?? [:]
  }

  func visit(_ url: String, project: String, title: String? = nil) {
    guard let url = Self.cleaned(url) else { return }
    projects[project] = Self.adding(url, to: projects[project] ?? [])
    if let title, !title.isEmpty { setTitle(title, of: url, project: project) }
    if projects.count > Self.projectLimit {
      let oldest = projects.min { ($0.value.first?.at ?? .distantPast) < ($1.value.first?.at ?? .distantPast) }
      projects[oldest!.key] = nil
    }
    save()
  }

  func setTitle(_ title: String, of url: String, project: String) {
    guard let url = Self.cleaned(url), let index = projects[project]?.firstIndex(where: { Self.samePage($0.url, url) }) else { return }
    projects[project]![index].title = String(title.prefix(512))
    save()
  }

  func remove(_ url: String, project: String) {
    projects[project]?.removeAll { $0.url == url }
    save()
  }

  func clear() {
    projects = [:]
    save()
  }

  private func save() {
    guard !AppModel.isStudio, let data = try? JSONEncoder().encode(projects) else { return }
    UserDefaults.standard.set(data, forKey: Self.key)
  }

  /// An address as it is kept: complete, and without a name or password.
  static func cleaned(_ raw: String) -> String? {
    guard let normal = try? Address.normalize(raw), var url = WebURL(normal) else { return nil }
    url.user = ""
    return url.href.count > 2048 ? nil : url.href
  }

  private static func key(of url: String) -> String {
    guard var parsed = WebURL(url) else { return url }
    if Hosts.isThisMachine(parsed.hostname) { parsed.hostname = "localhost" }
    return parsed.href
  }

  private static func samePage(_ one: String, _ other: String) -> Bool { key(of: one) == key(of: other) }

  private static func isStableLocal(_ url: String) -> Bool { WebURL(url).map { Hosts.isThisMachine($0.hostname) } ?? false }

  /// Puts a page first. One that is there already keeps its local address over a passing remote one.
  static func adding(_ url: String, to entries: [Visit], at date: Date = .now) -> [Visit] {
    let existing = entries.first { samePage($0.url, url) }
    let keeps = existing.map { isStableLocal($0.url) || !isStableLocal(url) } ?? false
    let visit = Visit(url: keeps ? existing!.url : url, at: date, title: existing?.title)
    return Array(([visit] + entries.filter { !samePage($0.url, url) }).prefix(entryLimit))
  }
}
