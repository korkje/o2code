import Foundation
import T3Kit

/// A message that was begun and not sent, as the thread list shows it.
package struct UnsentDraft: Codable, Hashable, Identifiable {
  /// The same as the message box keeps it under.
  package let id: String
  package let preview: String
  package let createdAt: Date
  private let server: String?
  private let project: String?
  private let thread: String?
  private let draft: String?

  init(at place: Destination, id: String, text: String, attachments: Int, createdAt: Date) {
    self.id = id
    self.createdAt = createdAt
    preview = Self.preview(text, attachments: attachments)
    switch place {
    case .thread(let ref): (server, project, thread, draft) = (ref.server, nil, ref.id, nil)
    case .newThread(let ref, let draft): (server, project, thread, self.draft) = (ref?.server, ref?.id, nil, draft)
    case .settings, .page: (server, project, thread, draft) = (nil, nil, nil, nil)
    }
  }

  package var projectRef: Ref? { server.flatMap { server in project.map { Ref(server: server, id: $0) } } }
  /// It is for a thread that does not exist yet.
  package var isNewThread: Bool { thread == nil }

  package var place: Destination {
    if let server, let thread { return .thread(Ref(server: server, id: thread)) }
    return .newThread(projectRef, draft: draft ?? UUID().uuidString)
  }

  /// The first line, with links as their words.
  static func preview(_ text: String, attachments: Int) -> String {
    let plain = text.replacing(/!?\[([^\]]*)\]\([^)\s]*\)/) { $0.1 }.trimmingCharacters(in: .whitespacesAndNewlines)
    if let line = plain.split(whereSeparator: \.isNewline).first { return String(line) }
    return attachments == 1 ? "1 attachment" : "\(attachments) attachments"
  }

  static func data(_ drafts: [UnsentDraft]) -> Data { (try? JSONEncoder().encode(drafts)) ?? Data() }
  static func read(_ data: Data) -> [UnsentDraft] { ((try? JSONDecoder().decode([UnsentDraft].self, from: data)) ?? []).sorted { $0.createdAt > $1.createdAt } }
}
