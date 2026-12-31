import Foundation
import Observation
import T3Kit

/// What a running action has said so far, folded from `git.runStackedAction`.
struct Progress: Equatable {
  var title: String
  var hook: String?
  /// The last line a hook wrote.
  var line: String?
  /// When the step on screen began.
  var since: Date
  /// Everything worth reading if it goes wrong.
  var log: [String] = []
  var failure: String?
  var result: JSON?

  init(_ title: String, now: Date = .now) { (self.title, since) = (title, now) }

  var label: String { hook.map { "Running \($0)…" } ?? title }

  mutating func apply(_ event: JSON, now: Date = .now) {
    switch event["kind"]?.string {
    case "phase_started":
      title = event["label"]?.string?.replacing("...", with: "…") ?? title
      (hook, line, since) = (nil, nil, now)
      log.append(title)
    case "hook_started":
      (hook, line, since) = (event["hookName"]?.string, nil, now)
    case "hook_output":
      guard let text = event["text"]?.string else { break }
      line = text
      log.append(text)
    case "hook_finished":
      if let exit = event["exitCode"]?.int, exit != 0 { log.append("\(hook ?? "Hook") failed with exit code \(exit).") }
      (hook, line) = (nil, nil)
    case "action_failed": failure = event["message"]?.string
    case "action_finished": result = event["result"]
    default: break
    }
  }

  static func elapsed(_ seconds: Int) -> String { seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s" }
}

/// The latest Git work in one checkout: running, finished or failed.
@Observable final class Activity {
  enum Next: Equatable {
    case open(String, url: String)
    case run(String, StackedAction)
  }

  struct Done: Equatable {
    var title: String
    var detail: String?
    var next: Next?
  }

  struct Failure: Equatable, Identifiable {
    var title: String
    var message: String
    var log: [String] = []
    var id: String { title + message }
    /// The part worth showing where there is little room: without the server's name for the step and the folder.
    var summary: String {
      guard message.hasPrefix("Git command failed in "), let end = message.range(of: "): ") else { return message }
      let cause = String(message[end.upperBound...])
      // Git's own words say more than the exit status.
      return cause.hasPrefix("Git command exited") ? log.last ?? cause : cause
    }
    /// What went wrong and everything said before it.
    var details: String { ([message] + (log.isEmpty ? [] : [""] + log)).joined(separator: "\n") }
    /// The whole of it, for the clipboard.
    var text: String { title + "\n" + details }
  }

  var progress: Progress?
  var canCancel = false
  var done: Done?
  var failure: Failure?
  @ObservationIgnored var task: Task<Void, Never>?
  @ObservationIgnored private var clearing: Task<Void, Never>?

  var isBusy: Bool { progress != nil }

  func start(_ title: String, canCancel: Bool = false) {
    clearing?.cancel()
    (done, failure, progress, self.canCancel) = (nil, nil, Progress(title), canCancel)
  }

  /// Success stays for ten seconds.
  func finish(_ done: Done) {
    progress = nil
    self.done = done
    clearing = Task { [weak self] in
      try? await Task.sleep(for: .seconds(10))
      if !Task.isCancelled { self?.done = nil }
    }
  }

  func fail(_ title: String, _ message: String) {
    failure = Failure(title: title, message: message, log: progress?.log ?? [])
    progress = nil
  }

  /// Ends an action that leaves nothing to say. Its task runs on, unlike after `cancel`.
  func clear() { progress = nil }

  func cancel() {
    task?.cancel()
    progress = nil
  }
}

/// The toast an action ends with.
extension Activity.Done {
  init(result: JSON?, terms: Terms) {
    let toast = result?["toast"]
    self.init(title: toast?["title"]?.string ?? "Done", detail: toast?["description"]?.string)
    let cta = toast?["cta"]
    let label = cta?["label"]?.string
    switch cta?["kind"]?.string {
    case "open_pr":
      if let url = cta?["url"]?.string { next = .open(label ?? "View \(terms.short)", url: url) }
    case "run_action":
      if let action = cta?["action"]?["kind"]?.string.flatMap(StackedAction.init) { next = .run(label ?? "Continue", action) }
    default: break
    }
  }
}

/// The words of a failed request. Git's refusals carry them as `detail`, sometimes with a reason.
enum Failures {
  static func describe(_ error: Error) -> String {
    if case ConnectionError.rejected(let cause) = error, let found = detail(in: cause) { return found }
    return error.localizedDescription
  }

  private static func detail(in json: JSON) -> String? {
    if let detail = json["detail"]?.string, !detail.isEmpty { return json["reason"]?.string.map { "\(detail) (\($0))" } ?? detail }
    if let message = json["message"]?.string, !message.isEmpty { return message }
    for inner in [json["error"], json["defect"], json["cause"]] {
      if let inner, let found = detail(in: inner) ?? inner.string { return found }
    }
    return (json.array ?? []).lazy.compactMap(detail(in:)).first
  }
}
