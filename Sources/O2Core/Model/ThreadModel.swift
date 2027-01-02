import AppKit
import Observation
import T3Kit

/// One thread's history, live while it is on screen.
@Observable package final class ThreadModel: Identifiable {
  package let id: Ref
  package private(set) var detail = ThreadDetail()
  package private(set) var blocks: [Block] = []
  package private(set) var pending: [PendingRequest] = []
  package private(set) var isLoadingOlder = false
  /// Why earlier messages did not come. They are asked for again only when the person says so.
  package private(set) var olderProblem: String?
  package private(set) var error: String?
  /// Output of commands someone opened, by entry id. Threads arrive without it to stay small.
  package private(set) var outputs: [String: String] = [:]

  /// The view of its text, for when a person comes back to it. Let go when it is no longer among the recent ones.
  @ObservationIgnored package var kept: AnyObject?

  /// The person just sent something from here, so its text comes into view once it is in the thread.
  @ObservationIgnored package var awaitsOwnMessage = false

  private var connection: Connection?
  private var task: Task<Void, Never>?

  package init(id: Ref) { self.id = id }

  package func attach(_ connection: Connection) {
    task?.cancel()
    self.connection = connection
    (error, olderProblem) = (nil, nil)
    // The new snapshot may start later than the old one ended, so older pages are loaded again.
    olderPages = []
    task = Task { [weak self, id = id.id] in
      while !Task.isCancelled {
        do {
          try await Self.follow(id, connection) { detail, blocks in self?.show(detail, blocks) }
          return
        } catch is OutOfStep {
          // Subscribing again brings a fresh snapshot.
          try? await Task.sleep(for: .milliseconds(200))
        } catch ConnectionError.closed {
          return  // The app model reconnects and attaches again.
        } catch {
          if !Task.isCancelled { self?.error = error.localizedDescription }
          return
        }
      }
    }
  }

  package func detach() {
    task?.cancel()
    task = nil
  }

  private struct OutOfStep: Error {}

  /// Folds the stream away from the main thread, so a long snapshot does not stall the window.
  @concurrent nonisolated private static func follow(
    _ id: String, _ connection: Connection, show: @MainActor (ThreadDetail, [Block]) -> Void
  ) async throws {
    var detail = ThreadDetail()
    try await connection.stream(ThreadDetail.method, ThreadDetail.request(id)) { items in
      for item in items where detail.apply(item) == .outOfStep { throw OutOfStep() }
      guard detail.isLoaded else { return }
      await show(detail, Transcript.blocks(detail))
    }
  }

  /// For a test run: made-up content in place of the server's.
  private var isPretending = false
  /// What the list would say of it.
  package private(set) var made: ThreadSummary?
  package func pretend(_ snapshot: JSON) {
    guard AppModel.isStudio else { return }
    var made = ThreadDetail()
    _ = made.apply(snapshot)
    (isPretending, detail, blocks, pending) = (true, made, Transcript.blocks(made), made.pending)
    self.made = snapshot["shell"].flatMap(ThreadSummary.made)
  }

  private func show(_ next: ThreadDetail, _ blocks: [Block]) {
    guard !Task.isCancelled, !isPretending else { return }
    var next = next
    // Older pages were loaded into the shown copy; the stream's own copy does not have them.
    for page in olderPages { next.add(page) }
    detail = next
    self.blocks = olderPages.isEmpty ? blocks : Transcript.blocks(next)
    pending = next.pending
  }

  // MARK: Older history

  private var olderPages: [HistoryPage] = []

  package func loadOlder() async {
    guard !isLoadingOlder, let cursor = detail.olderCursor, let connection else { return }
    isLoadingOlder = true
    olderProblem = nil
    defer { isLoadingOlder = false }
    do {
      let page = try await connection.history(threadId: id.id, before: cursor)
      guard self.connection === connection else { return }
      olderPages.append(page)
      detail.add(page)
      blocks = Transcript.blocks(detail)
    } catch {
      // A lost connection comes back with a fresh snapshot, and says so elsewhere.
      if self.connection === connection, case ConnectionError.closed = error {} else if self.connection === connection { olderProblem = error.localizedDescription }
    }
  }

  // MARK: Pictures

  /// Pictures in messages: `attachment:<id>` or `file:<path>`. A missing one stays out.
  package private(set) var pictures: [String: NSImage] = [:]
  /// The same as they came, for showing one in full.
  @ObservationIgnored package private(set) var pictureData: [String: Data] = [:]
  @ObservationIgnored private var picturesAsked: Set<String> = []

  package func loadPicture(_ key: String) async {
    // A film written as a picture would be fetched whole, only to turn out not to be one.
    let isFilm = ["mp4", "m4v", "mov", "webm", "mkv"].contains((key as NSString).pathExtension.lowercased())
    guard let connection, !isFilm, picturesAsked.insert(key).inserted else { return }
    let value = String(key[key.index(after: key.firstIndex(of: ":")!)...])
    let resource: JSON = key.hasPrefix("attachment:")
      ? ["_tag": "attachment", "attachmentId": .string(value)] : ["_tag": "media-file", "threadId": .string(id.id), "path": .string(value)]
    do {
      if let data = try await connection.asset(resource), let image = NSImage(data: data) { (pictureData[key], pictures[key]) = (data, image) }
    } catch ConnectionError.closed {
      picturesAsked.remove(key)
    } catch {}
  }

  // MARK: What steps did

  package func loadOutput(of entryId: String) async {
    guard outputs[entryId] == nil, let connection else { return }
    outputs[entryId] = ""
    let reply = try? await connection.call("orchestration.getTurnItem", ["threadId": .string(id.id), "itemId": .string(entryId)])
    outputs[entryId] = reply?["item"].map(EntryDetail.text) ?? "This is no longer there."
  }
}
