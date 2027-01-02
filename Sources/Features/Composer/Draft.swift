import AppKit
import O2Core
import T3Kit

extension AppModel {
  var composerKey: String { draftKey }

  var composingNew: Bool { if case .newThread = destination { true } else { false } }
  var composerProject: Ref? {
    if case .newThread(let project, _) = destination { return project }
    return selectedThread?.projectRef
  }
}

/// What the message box holds for one thread, or for a new one, beyond the text and chips that
/// the app's model keeps.
@Observable final class Draft {
  private static var drafts: [String: Draft] = [:]
  static func current(_ model: AppModel) -> Draft {
    let key = model.composerKey
    if let draft = drafts[key] { return draft }
    let draft = Draft(key: key)
    drafts[key] = draft
    return draft
  }

  /// A recalled prompt, for as long as the person leaves it as it is.
  struct Recalled: Equatable {
    /// Counted from the newest, which stays right when older pages load.
    var back: Int
    var source: String
    var text: String
    var chips: Set<String>
  }

  /// A queued message that is being changed in the box.
  struct Editing {
    var run: String
    /// What was in the box before, to put back.
    var saved: JSON
    var keys: [PastedKey] = []
  }

  let key: String
  var files: [Upload] = []
  /// The references in the text, as last seen.
  @ObservationIgnored private var placed: [DraftContext] = []
  /// What was deleted from the text. Undo brings back only the words.
  @ObservationIgnored private var setAside: [String: DraftContext] = [:]
  /// What Quick Look shows.
  var preview: URL?
  var fresh = false
  var sending = false
  /// Something, such as dictation, still has words for the message that is about to go.
  @ObservationIgnored private var isWaitingToSend = false
  var branch: String?
  var worktree: String?
  var currentBranch: String?
  /// The folder's branches as last read, so their list opens without waiting.
  var refs: [JSON] = []
  var additional: [ModelChoice] = []
  var project: Ref?
  var cursor = 0
  var recalled: Recalled?
  var suggestion: String?
  var popup: String?
  var stashOpen = false
  /// The person chose to have all of a long conversation read again.
  var keepsHistory = false
  /// Whether the folder of a new thread is a repository. Nil until it is known.
  var isRepo: Bool?
  var editing: Editing?
  var config: JSON?
  /// Pasted keys that wait to be secured. Only in memory, so never part of what is saved.
  var keys: [PastedKey] = []
  var adding: AddingSecret?
  var securing = false
  @ObservationIgnored var secureAgain = false
  /// The machine that holds the files of the keys secured here.
  var secretServer: String?
  var providerId: String?
  var queue = UserDefaults.standard.string(forKey: "followUpBehavior") == "queue" {
    didSet { if !AppModel.isStudio { UserDefaults.standard.set(queue ? "queue" : "steer", forKey: "followUpBehavior") } }
  }
  weak var field: PromptTextView?

  var providers: [JSON] { config?["providers"]?.array ?? [] }
  func provider(_ id: String?) -> JSON? { providers.first { $0["instanceId"]?.string == id } }
  /// What the server says about a model beyond what the app's own list keeps.
  func details(_ agent: String, _ model: String) -> JSON? {
    provider(agent)?["models"]?.array?.first { $0["slug"]?.string == model }
  }
  func searchable(_ agent: Agent, _ model: Agent.Model) -> Search.Model {
    let details = details(agent.id, model.id)
    return .init(
      driver: agent.driver, agent: agent.name, name: model.name, slug: model.id,
      shortName: details?["shortName"]?.string ?? "", subProvider: details?["subProvider"]?.string ?? "",
      isFavorite: Self.favorites.contains(agent.id + "/" + model.id))
  }
  /// Models as agent/model. A test keeps its own.
  static var favorites: Set<String> = AppModel.isStudio ? [] : Set(UserDefaults.standard.stringArray(forKey: "composer.favorites") ?? []) {
    didSet { if !AppModel.isStudio { UserDefaults.standard.set(Array(favorites), forKey: "composer.favorites") } }
  }

  private var loaded = false
  private var saveTask: Task<Void, Never>?
  private var accepted: JSON?
  private var retryRequests: [JSON: Command.Request] = [:]
  private var completed: [JSON: JSON] = [:]
  private var storageKey: String { "composer.draft." + key }
  private static var memory: [JSON] = {
    if AppModel.isStudio { return [] }
    return (UserDefaults.standard.stringArray(forKey: "composer.stash") ?? []).compactMap { try? JSON.parse($0) }
  }()
  var stashes: [JSON] { Self.memory }

  init(key: String) { self.key = key }

  func appear(_ model: AppModel) {
    guard model.composerKey == key else { return }
    if !loaded {
      loaded = true
      // Before new threads had a draft each, there was one for all of them.
      let old = "composer.draft.new"
      if !AppModel.isStudio, key.hasPrefix("new "), model.draft.isEmpty, let value = UserDefaults.standard.string(forKey: old) {
        if UserDefaults.standard.string(forKey: storageKey) == nil { UserDefaults.standard.set(value, forKey: storageKey) }
        UserDefaults.standard.removeObject(forKey: old)
      }
      if !AppModel.isStudio, let value = UserDefaults.standard.string(forKey: storageKey), let saved = try? JSON.parse(value),
        model.draft.isEmpty {
        let existing = model.contexts
        restore(saved, model)
        for item in existing { model.attach(item) }
      }
    }
    if let accepted, snapshot(model) == accepted { clear(model) }
    if project != model.composerProject {
      branch = nil
      worktree = nil
      currentBranch = nil
      refs = []
      isRepo = nil
      additional = []
      if project?.server != model.composerProject?.server, project != nil, let ref = model.composerProject, model.composingNew {
        model.choice = model.server?.defaultModel(projectId: ref.id)
      }
      project = model.composerProject
    }
    cursor = model.draft.utf16.count
    queue = UserDefaults.standard.string(forKey: "followUpBehavior") == "queue"
    anchor(model)
  }

  // MARK: References

  /// The field, while it shows this draft.
  private var shownField: PromptTextView? { field.flatMap { $0.draft === self && $0.window != nil && !$0.hasMarkedText() ? $0 : nil } }

  /// Puts what was attached elsewhere in the text, where the caret is, and takes out what was removed elsewhere.
  func anchor(_ model: AppModel) {
    guard model.composerKey == key else { return }
    let keys = Set(model.contexts.map(\.key))
    for gone in placed where !keys.contains(gone.key) { unplace(gone.key, model) }
    for item in model.contexts where !DraftContext.onShelf(item.kind) && !item.inBox.isEmpty {
      let text = (shownField?.string ?? model.draft) as NSString
      if let mark = Recall.marks(in: text).first(where: { $0.key == item.key }) {
        // A comment that was changed can have another name.
        if text.substring(with: mark.range) != item.inBox { replace(mark.range, with: item.inBox, model) }
      } else {
        place(item.inBox, at: NSRange(location: min(cursor, text.length), length: 0), model)
      }
    }
    placed = model.contexts.filter { !DraftContext.onShelf($0.kind) }
    save(model)
  }

  /// What is deleted from the text is no longer attached, until Undo brings it back. What stands above the text stays there.
  func follow(_ text: String, _ model: AppModel) {
    guard !placed.isEmpty || !setAside.isEmpty else { return }
    let there = Recall.places(in: text)
    let gone = placed.filter { there[$0.key] == nil }
    for item in gone { setAside[item.key] = item }
    let back = setAside.values.filter { there[$0.key] != nil }
    for item in back { setAside[item.key] = nil }
    guard !gone.isEmpty || !back.isEmpty else { return }
    let keys = Set(gone.map(\.key))
    placed.removeAll { keys.contains($0.key) }
    placed += back
    model.contexts.removeAll { keys.contains($0.key) }
    for item in back { model.attach(item) }
  }

  /// Pasted text with the references this draft knows, as after Cut. Others, copied from another thread, are only their names.
  func adopted(_ text: String, _ model: AppModel) -> String {
    let marks = Recall.marks(in: text as NSString)
    guard !marks.isEmpty else { return text }
    let known = Set(model.contexts.map(\.key) + files.map(\.id) + setAside.keys)
    let value = NSMutableString(string: text)
    for mark in marks.reversed() where mark.kind != "quote" && !known.contains(mark.key) {
      value.replaceCharacters(in: mark.range, with: (text as NSString).substring(with: mark.label))
    }
    return value as String
  }

  private func place(_ reference: String, at range: NSRange, _ model: AppModel) {
    let text = (shownField?.string ?? model.draft) as NSString
    func isSpace(_ index: Int) -> Bool { UnicodeScalar(text.character(at: index)).map(CharacterSet.whitespacesAndNewlines.contains) ?? false }
    let (start, end) = (min(range.location, text.length), min(NSMaxRange(range), text.length))
    let before = start > 0 && !isSpace(start - 1) ? " " : ""
    replace(NSRange(location: start, length: end - start), with: before + reference + (end < text.length && isSpace(end) ? "" : " "), model)
  }

  private func unplace(_ key: String, _ model: AppModel) {
    let text = (shownField?.string ?? model.draft) as NSString
    for mark in Recall.marks(in: text).reversed() where mark.key == key {
      var range = mark.range
      if NSMaxRange(range) < text.length, text.character(at: NSMaxRange(range)) == 32 { range.length += 1 }
      replace(range, with: "", model)
    }
  }

  private func replace(_ range: NSRange, with text: String, _ model: AppModel) {
    guard let field = shownField, field.isEditable else {
      model.draft = (model.draft as NSString).replacingCharacters(in: range, with: text)
      return
    }
    // A step of its own for Undo, apart from the words typed around it.
    field.breakUndoCoalescing()
    field.insertText(text, replacementRange: range)
    field.breakUndoCoalescing()
  }

  // MARK: Keeping

  func snapshot(_ model: AppModel) -> JSON {
    var value: [String: JSON] = [
      "text": JSON(model.draft), "contexts": .array(model.contexts.map(\.record)), "files": .array(files.map(\.saved)),
      "fresh": .bool(fresh),
    ]
    if let secretServer { value["secretServer"] = JSON(secretServer) }
    return .object(value)
  }

  private func isEmpty(_ value: JSON) -> Bool {
    value["text"]?.string?.isEmpty != false && value["contexts"]?.array?.isEmpty != false
      && value["files"]?.array?.isEmpty != false && value["fresh"]?.bool != true
  }

  /// Takes it out of the app. Its files stay at the server until nobody can want it back.
  static func discard(_ key: String, _ model: AppModel) -> (putBack: () -> Void, over: () -> Void) {
    let name = "composer.draft." + key
    let (draft, kept) = (drafts.removeValue(forKey: key), AppModel.isStudio ? nil : UserDefaults.standard.string(forKey: name))
    draft?.saveTask?.cancel()
    if kept != nil { UserDefaults.standard.removeObject(forKey: name) }
    return (
      putBack: {
        drafts[key] = draft
        if let kept { UserDefaults.standard.set(kept, forKey: name) }
      },
      over: {
        let files = draft?.files ?? kept.flatMap { try? JSON.parse($0) }?["files"]?.array?.compactMap(Upload.init(saved:)) ?? []
        for file in files { file.remove(from: model.server(file.serverId)) }
      })
  }

  func save(_ model: AppModel, immediate: Bool = false) {
    guard model.composerKey == key else { return }
    model.keepDraft(files: files.count)
    guard !AppModel.isStudio else { return }
    saveTask?.cancel()
    // While a queued message is edited, the draft that waits is the one to keep.
    let value = editing?.saved ?? snapshot(model)
    let name = storageKey
    if isEmpty(value) { return UserDefaults.standard.removeObject(forKey: name) }
    if immediate { return UserDefaults.standard.set(value.serialized(), forKey: name) }
    saveTask = Task {
      do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
      let encoded = await Self.encode(value)
      if !Task.isCancelled { UserDefaults.standard.set(encoded, forKey: name) }
    }
  }

  @concurrent nonisolated private static func encode(_ value: JSON) async -> String { value.serialized() }

  func restore(_ saved: JSON, _ model: AppModel) {
    model.draft = saved["text"]?.string ?? ""
    model.contexts = saved["contexts"]?.array?.compactMap(DraftContext.init(record:)) ?? []
    (placed, setAside) = ([], [:])
    files = saved["files"]?.array?.compactMap(Upload.init(saved:)) ?? []
    fresh = saved["fresh"]?.bool == true
    secretServer = saved["secretServer"]?.string
    recalled = nil
    cursor = model.draft.utf16.count
    save(model, immediate: true)
  }

  func clear(_ model: AppModel) {
    accepted = nil
    for file in files { file.remove() }
    (keys, adding) = ([], nil)
    restore([:], model)
  }

  // MARK: Stash

  private func persistStash() {
    if !AppModel.isStudio { UserDefaults.standard.set(Self.memory.map { $0.serialized() }, forKey: "composer.stash") }
  }

  /// ⌘S: puts the draft away, or with an empty box brings one back.
  func stash(_ model: AppModel, index: Int? = nil) {
    guard !sending, editing == nil else { return NSSound.beep() }
    if index == nil && !keys.isEmpty { model.problem = "Secure or remove pending keys before stashing."; return }
    if index == nil && (!model.draft.isEmpty || !files.isEmpty || !model.contexts.isEmpty) {
      guard files.allSatisfy({ $0.attachment != nil }) else {
        model.problem = files.contains { $0.failure != nil }
          ? "Remove or retry the attachment that failed before stashing." : "Wait for uploads to finish before stashing."
        return
      }
      guard Self.memory.count < 100 else { model.problem = "Your stash holds 100 prompts. Restore one first."; return }
      Self.memory.insert(snapshot(model), at: 0)
      clear(model)
    } else {
      guard !Self.memory.isEmpty else { return NSSound.beep() }
      if Self.memory.count > 1 && index == nil { stashOpen = true; return }
      let i = index ?? 0
      guard let value = Self.memory[safe: i] else { return }
      if value["files"]?.array?.contains(where: { $0["server"]?.string != model.server?.id }) == true {
        model.problem = "Restore this prompt on the machine where you attached its files."
        return
      }
      if let machine = value["secretServer"]?.string, machine != model.server?.id {
        model.problem = "Restore this prompt on the machine where you secured its keys."
        return
      }
      // What is in the box now takes the place of the one that is restored.
      let current = snapshot(model)
      restore(value, model)
      Self.memory.remove(at: i)
      if !isEmpty(current) { Self.memory.insert(current, at: 0) }
      stashOpen = false
    }
    persistStash()
  }

  func discardStash(_ index: Int) {
    guard Self.memory.indices.contains(index) else { return }
    Self.memory.remove(at: index)
    if Self.memory.isEmpty { stashOpen = false }
    persistStash()
    stashChanges += 1
  }
  /// Tells the stash list to draw again, since the stash itself is shared by all threads.
  var stashChanges = 0

  // MARK: Attaching

  func attach(_ url: URL, data: Data? = nil, id: String? = nil, model: AppModel) {
    guard let server = model.server, !sending else { return }
    if url.hasDirectoryPath {
      guard server.isThisMac else { model.problem = "Folders can only be added on this Mac."; return }
      var path = url.path(percentEncoded: false)
      if path.count > 1, path.hasSuffix("/") { path.removeLast() }
      let link = Message.fileLink(path) + " "
      if let field, field.draft === self {
        let text = field.string as NSString
        let at = field.selectedRange().location
        let space = at > 0 && !(text.substring(with: NSRange(location: at - 1, length: 1)).first?.isWhitespace ?? true)
        field.insertText((space ? " " : "") + link, replacementRange: field.selectedRange())
      } else {
        model.draft += (model.draft.isEmpty || model.draft.last?.isWhitespace == true ? "" : " ") + link
      }
      return
    }
    guard files.count + Self.attachments(of: model.contexts).count < 100 else { model.problem = "Attach up to 100 files per message."; return }
    let file = Upload(url: url, data: data, id: id, server: server)
    files.append(file)
    if id != nil { return retry(file, model) }
    // As in T3: among words it gets a name where the caret is. In an empty box the picture above says enough.
    let selection = shownField?.selectedRange()
    if selection.map({ $0.length > 0 }) == true || hasWords(model) { place(file.reference, at: selection ?? NSRange(location: cursor, length: 0), model) }
    retry(file, model)
    save(model)
  }

  private func hasWords(_ model: AppModel) -> Bool {
    let text = (shownField?.string ?? model.draft) as NSString
    let rest = NSMutableString(string: text)
    for mark in Recall.marks(in: text).reversed() { rest.deleteCharacters(in: mark.range) }
    return !(rest as String).allSatisfy(\.isWhitespace)
  }

  func retry(_ file: Upload, _ model: AppModel) {
    guard let server = model.server else { return }
    let limit = FileInfo.fileLimit(host: server.address, capability: config?["environment"]?["capabilities"]?["fileAttachments"])
    let attached = Self.imageBytes(Self.attachments(of: model.contexts))
    file.start(on: server, fileLimit: limit) {
      self.files.filter { $0 !== file }.reduce(attached) { $0 + $1.imageBytes }
    } changed: { self.save(model) }
  }

  func remove(_ file: Upload, _ model: AppModel) {
    file.remove(from: model.server(file.serverId))
    files.removeAll { $0 === file }
    unplace(file.id, model)
    save(model)
  }

  // MARK: Sent messages back in the box

  /// What sent messages held beyond their words, by their text. It is read while they are still in
  /// the thread, since "edit from here" takes a message out before its text reaches the box.
  private static var sent: [String: JSON] = [:]

  static func isLinked(_ entry: Entry) -> Bool {
    guard case .user(let text, _) = entry.content else { return false }
    return text.contains("](t3-context://") || text == Message.attachmentsOnly
  }

  func remember(_ model: AppModel) async {
    guard let thread = model.openThread, thread.detail.entries.contains(where: { entry in
      guard Self.isLinked(entry), case .user(let text, _) = entry.content else { return false }
      return Self.sent[text] == nil
    }) else { return }
    let reply = try? await model.server?.connection?.call(
      "orchestration.getThreadProjection", ["threadId": JSON(thread.id.id), "fields": ["messages"]])
    for message in (reply?["projection"] ?? reply)?["messages"]?.array ?? [] where message["role"]?.string == "user" {
      guard let text = message["text"]?.string, message["context"] != nil || message["attachments"]?.array?.isEmpty == false
      else { continue }
      if Self.sent.count >= 500 { Self.sent.removeAll() }
      Self.sent[text] = message
    }
  }

  /// Turns the links of a message that was put in the box from elsewhere, as by "edit from here",
  /// into chips, with its files attached anew.
  func absorb(_ model: AppModel) async {
    guard model.composerKey == key, editing == nil else { return }
    let source = model.draft
    let thread = model.openThread
    var records: [JSON] = []
    var attachments: [JSON] = []
    var found = false
    let needsRecords = !Recall.references(in: source).isEmpty || Recall.prompt(source).isEmpty
    var message = Self.sent[source]
    if message == nil, needsRecords, let thread { message = await self.message(written: source, in: thread, model) }
    if needsRecords, let message {
      found = true
      records = message["context"]?["records"]?.array ?? []
      attachments = message["attachments"]?.array ?? []
    }
    guard model.composerKey == key, model.draft == source else { return }
    var text = source
    if text.hasPrefix("Ultrathink:\n") { text.removeFirst("Ultrathink:\n".count) }
    if text == Message.attachmentsOnly { text = "" }
    var restored = Recall.restore(text, records: records, removingUnknown: found)
    // Images and files come back as new uploads, since the old ones belong to the message.
    let again = restored.contexts.filter { ["image", "file"].contains($0.kind) }
    restored.contexts.removeAll { ["image", "file"].contains($0.kind) }
    model.draft = restored.text
    for context in restored.contexts { model.attach(context) }
    for attachment in attachments {
      let context = again.first { $0.fields["attachmentId"] == attachment["id"] }
      guard let id = attachment["id"], let name = attachment["name"]?.string, let server = model.server,
        let data = try? await server.connection?.asset(["_tag": "attachment", "attachmentId": id]),
        model.composerKey == key else { continue }
      // With the id it had, its reference in the text still stands for it.
      attach(FileInfo.temporary(name), data: data, id: context?.id ?? UUID().uuidString.lowercased(), model: model)
    }
    save(model)
  }

  private func message(written text: String, in thread: ThreadModel, _ model: AppModel) async -> JSON? {
    let reply = try? await model.server?.connection?.call(
      "orchestration.getThreadProjection", ["threadId": JSON(thread.id.id), "fields": ["messages"]])
    let messages = (reply?["projection"] ?? reply)?["messages"]?.array ?? []
    return messages.last { $0["text"]?.string == text && $0["role"]?.string == "user" }
  }

  // MARK: History

  /// The recalled prompt that is in the box as it was put there.
  private func active(_ model: AppModel) -> Recalled? {
    guard let recalled, recalled.text == model.draft, Set(model.contexts.map(\.id)) == recalled.chips else { return nil }
    return recalled
  }

  /// An arrow key in the box. True when history took it.
  func history(older: Bool, _ model: AppModel) -> Bool {
    guard let thread = model.openThread, files.isEmpty, editing == nil else { return false }
    let active = active(model)
    guard active != nil || model.draft.isEmpty && model.contexts.isEmpty && older else { return false }
    let entries = Recall.entries(thread.detail.entries.compactMap { entry in
      guard case .user(let text, _) = entry.content, entry.sender == nil else { return nil }
      return text
    })
    var index = active.map { entries.count - 1 - $0.back }
    // New messages move the count, so the entry itself is looked up again.
    if let active, index.flatMap({ entries[safe: $0] }) != active.source { index = entries.lastIndex(of: active.source) }
    switch Recall.step(older: older, count: entries.count, active: index, isEmpty: model.draft.isEmpty) {
    case .recall(let next):
      recall(entries[next], back: entries.count - 1 - next, model)
      return true
    case .clear:
      recalled = nil
      model.draft = ""
      model.contexts = []
      save(model)
      return true
    case .stay:
      guard older, thread.detail.olderCursor != nil else { return active != nil }
      if !thread.isLoadingOlder {
        Task {
          let (cursor, text) = (thread.detail.olderCursor, model.draft)
          await thread.loadOlder()
          if model.openThread === thread, model.draft == text, thread.detail.olderCursor != cursor { _ = history(older: true, model) }
        }
      }
      return true
    }
  }

  private func recall(_ source: String, back: Int, _ model: AppModel) {
    let restored = Recall.restore(source, removingUnknown: true)
    model.draft = restored.text
    model.contexts = restored.contexts
    recalled = Recalled(back: back, source: source, text: restored.text, chips: Set(restored.contexts.map(\.id)))
    save(model)
    guard !Recall.references(in: source).isEmpty, let thread = model.openThread else { return }
    // Threads and machines that were mentioned come back once the message's records are read.
    Task {
      let reply = try? await model.server?.connection?.call(
        "orchestration.getThreadProjection", ["threadId": JSON(thread.id.id), "fields": ["messages"]])
      let message = (reply?["projection"] ?? reply)?["messages"]?.array?.last { Recall.prompt($0["text"]?.string ?? "") == source }
      guard model.openThread === thread, recalled?.source == source, active(model) != nil,
        let records = message?["context"]?["records"]?.array else { return }
      let full = Recall.restore(source, records: records, removingUnknown: true)
      recalled?.text = full.text
      recalled?.chips = Set(full.contexts.map(\.id))
      model.draft = full.text
      model.contexts = full.contexts
      save(model)
    }
  }

  // MARK: Queued messages

  /// Opens a queued message in the box. The draft that was there waits.
  func edit(_ run: String, _ model: AppModel) async {
    guard model.composerKey == key, editing == nil, !sending, let thread = model.openThread else { return }
    do {
      guard files.allSatisfy({ $0.attachment != nil }) else { throw ComposeError("Wait for uploads to finish first.") }
      let reply = try await model.server?.connection?.call(
        "orchestration.getThreadProjection", ["threadId": JSON(thread.id.id), "fields": ["messages", "runs"]])
      let projection = reply?["projection"] ?? reply
      guard model.composerKey == key, editing == nil,
        let message = projection?["runs"]?.array?.first(where: { $0["id"]?.string == run }).flatMap({ found in
          projection?["messages"]?.array?.first { $0["id"] == found["userMessageId"] }
        }), var text = message["text"]?.string else { throw ComposeError("This message is no longer waiting.") }
      if text == Message.attachmentsOnly { text = "" }
      var restored = Recall.restore(text, records: message["context"]?["records"]?.array ?? [], removingUnknown: true)
      // Attachments that no link stands for still get a chip, so they can be taken out.
      for attachment in message["attachments"]?.array ?? [] {
        guard let id = attachment["id"], !restored.contexts.contains(where: { $0.fields["attachmentId"] == id }),
          var fields = attachment.object, let kind = fields.removeValue(forKey: "type")?.string else { continue }
        fields["id"] = nil
        fields["attachmentId"] = id
        restored.contexts.append(DraftContext(kind: kind, label: attachment["name"]?.string ?? kind, fields: fields))
      }
      let saved = snapshot(model)
      recalled = nil
      files = []
      fresh = false
      model.draft = restored.text
      model.contexts = restored.contexts
      editing = Editing(run: run, saved: saved, keys: keys)
      (keys, secretServer) = ([], nil)
      field?.window?.makeFirstResponder(field)
    } catch { model.problem = error.localizedDescription }
  }

  func cancelEdit(_ model: AppModel) {
    guard let editing, model.composerKey == key else { return }
    for file in files { file.remove(from: model.server(file.serverId)) }
    self.editing = nil
    keys = editing.keys
    restore(editing.saved, model)
  }

  /// Pictures and files that came as context, from the browser or an earlier message, as attachments.
  static func attachments(of contexts: [DraftContext]) -> [JSON] {
    contexts.compactMap { context in
      guard ["image", "file"].contains(context.kind), let id = context.fields["attachmentId"] else { return nil }
      var fields = context.fields.filter { ["name", "mimeType", "sizeBytes"].contains($0.key) }
      fields["id"] = id
      fields["type"] = JSON(context.kind)
      return .object(fields)
    }
  }

  private func saveEdit(_ model: AppModel) async {
    guard let editing, let thread = model.selectedThread, let server = model.server, canSend(model) else { return }
    let contexts = model.contexts + files.compactMap(\.context)
    var (text, records) = Message.compose(model.draft, contexts: contexts)
    let attachments = Self.attachments(of: contexts)
    if text.isEmpty && !attachments.isEmpty { text = Message.attachmentsOnly }
    guard fits(text, contexts, model) else { return }
    sending = true
    defer { sending = false }
    var request = Command.unqueue(threadId: thread.id, runId: editing.run).request()
    var fields = request.payload.object ?? [:]
    fields["type"] = "queued-run.edit"
    fields["text"] = JSON(text)
    fields["context"] = records ?? ["version": 1, "records": []]
    fields["attachments"] = .array(attachments)
    request.payload = .object(fields)
    guard await model.deliver(request, to: server) != nil, model.composerKey == key else { return }
    self.editing = nil
    for file in files { file.remove() }
    keys = editing.keys
    restore(editing.saved, model)
  }

  /// Puts a waiting message before another one, or last.
  func move(_ run: String, before: String?, _ model: AppModel) {
    queueCommand("queued-run.reorder", model, ["runId": JSON(run), "beforeRunId": JSON(before)])
  }

  /// A change to the queue that the app's model has no command for.
  func queueCommand(_ type: String, _ model: AppModel, _ extra: [String: JSON] = [:]) {
    guard let thread = model.selectedThread, let server = model.server else { return }
    var request = Command.stop(threadId: thread.id).request()
    var fields = request.payload.object ?? [:]
    fields["type"] = JSON(type)
    request.payload = .object(fields.merging(extra) { $1 })
    Task { await model.deliver(request, to: server) }
  }

  // MARK: Sending

  func isBlank(_ model: AppModel) -> Bool {
    files.isEmpty && model.contexts.isEmpty && model.draft.allSatisfy(\.isWhitespace)
  }

  func canSend(_ model: AppModel) -> Bool {
    !sending && model.server?.status == .online && model.composerProject != nil && (!model.composingNew || model.choice != nil)
      && (!isBlank(model) || Extensions.app.isAddingWords()) && secretBlock(model) == nil && (model.composingNew || model.selectedThread?.departure?.closesComposer != true)
      && files.allSatisfy { $0.attachment != nil && $0.failure == nil && !$0.expired && $0.serverId == model.server?.id }
  }

  /// How much a message would make Claude read again at full price, when it is better summed up first.
  func compacting(_ model: AppModel) -> Double? {
    guard !model.composingNew, editing == nil, !fresh, additional.isEmpty, let thread = model.openThread, thread.pending.isEmpty,
      let server = model.server, let agent = model.choice?.agentId, server.agent(agent)?.driver == "claudeAgent",
      provider(agent)?["slashCommands"]?.array?.contains(where: { $0["name"] == "compact" }) == true,
      Self.sumsUpOnReturn(server.settings, agent: agent)
    else { return nil }
    return thread.detail.staleMemory(at: .now)?.tokens
  }

  /// The agent's own setting, else the machine's (resolveIdleCompaction). Older servers had a switch for it.
  static func sumsUpOnReturn(_ settings: JSON, agent: String) -> Bool {
    let own = settings["providerInstances"]?[agent]?["config"]?["idleCompaction"]?.string
    let mode = own.flatMap { $0 == "default" ? nil : $0 } ?? settings["idleCompaction"]?.string ?? settings["compactIdleThreads"]?.string
    return mode != "off"
  }

  /// A turn that was cut short, which an empty box offers to go on with.
  func resumable(_ model: AppModel) -> Run? {
    guard !model.composingNew, editing == nil, !sending, isBlank(model), model.server?.status == .online, let thread = model.openThread, thread.pending.isEmpty,
      model.selectedThread?.departure?.closesComposer != true else { return nil }
    return thread.detail.resumable
  }

  func resume(_ run: Run, _ model: AppModel) {
    guard let thread = model.openThread, let server = model.server else { return }
    sending = true
    Task {
      defer { sending = false }
      let holdsQueue = !thread.detail.queued.isEmpty
      if await model.deliver(Command.resume(threadId: thread.id.id, runId: run.id).request(), to: server) != nil, holdsQueue { queueCommand("queue.resume", model) }
    }
  }

  static func imageBytes(_ attachments: [JSON]) -> Int {
    attachments.reduce(0) { sum, item in
      guard item["type"] == "image", let size = item["sizeBytes"]?.int else { return sum }
      return sum + min(max(0, size), 81 * 1024 * 1024)
    }
  }

  private func fits(_ text: String, _ contexts: [DraftContext], _ model: AppModel) -> Bool {
    let attachments = Self.attachments(of: contexts)
    guard attachments.count <= 100, Self.imageBytes(attachments) <= 80 * 1024 * 1024 else {
      model.problem = "Attach up to 100 files with at most 80 MB of images."
      return false
    }
    if text.utf16.count <= Message.limit && contexts.count <= Message.contextLimit { return true }
    model.problem = "A message can contain up to 120,000 characters and 200 context items."
    return false
  }

  /// `/clear` can start a fresh session in this thread.
  func canClear(_ model: AppModel) -> Bool {
    editing == nil && config?["environment"]?["capabilities"]?["freshContext"]?.bool == true
      && model.openThread?.detail.entries.isEmpty == false
  }

  func canFork(_ model: AppModel) -> Bool {
    editing == nil && !model.composingNew
      && model.openThread?.detail.entries.contains { if case .assistant = $0.content { true } else { false } } == true
  }

  func canAskAside(_ model: AppModel) -> Bool { canFork(model) && model.selectedThread?.isChild == false }

  /// Nil as well where nobody would look for it.
  func noSideReason(_ model: AppModel) -> String? {
    guard editing == nil, let thread = model.selectedThread, !canAskAside(model) else { return nil }
    if thread.isSideChat { return "Side chats can’t start side chats" }
    return thread.isChild ? "Subagents can’t start side chats" : "There is no answer yet to ask about"
  }

  /// Commands T3 carries out itself rather than sending. They only count on their own.
  private func runCommand(_ text: String, _ model: AppModel) async -> Bool {
    guard files.isEmpty, model.contexts.isEmpty else { return false }
    let command = text.lowercased()
    if command == "/model" {
      model.draft = ""
      popup = "modelPicker.toggle"
    } else if command == "/clear", canClear(model) {
      model.draft = ""
      fresh = true
      save(model)
    } else if command == "/fork", canFork(model) {
      await fork(model, question: nil)
    } else if let question = Message.sideQuestion(text), canAskAside(model) {
      await fork(model, question: question)
    } else {
      return false
    }
    return true
  }

  /// `/fork` opens a thread of its own; with a question, `/side` asks it beside this one.
  func fork(_ model: AppModel, question: String?) async {
    guard let thread = model.selectedThread, let server = model.server else { return }
    sending = true
    defer { sending = false }
    let target = UUID().uuidString.lowercased()
    let command = Command.fork(
      threadId: thread.id, runId: nil, into: target,
      title: question == nil ? thread.title + " fork" : "Side chat", isSideChat: question != nil)
    let typed = model.draft
    guard await model.deliver(command.request(), to: server) != nil else { return }
    // It reaches the thread list apart from the answer.
    for _ in 0..<100 where server.shell.threads[target] == nil { try? await Task.sleep(for: .milliseconds(50)) }
    guard model.composerKey == key, model.draft == typed else { return }
    model.draft = ""
    save(model, immediate: true)
    let ref = Ref(server: server.id, id: target)
    guard let question else { model.destination = .thread(ref); return }
    if !question.isEmpty, await model.deliver(Command.send(threadId: target, text: question, delivery: .auto).request(), to: server) == nil {
      model.setSideDraft(ref) { $0.text = question }
    }
    model.show(.thread(target, title: "Side Chat"))
  }

  /// The requests that would send the draft: one for an open thread, one per model for a new one.
  func requests(_ model: AppModel, text: String, records: JSON?, alternate: Bool) -> [Command.Request] {
    let attachments = JSON.array(files.compactMap(\.attachment) + Self.attachments(of: model.contexts))
    if let thread = model.selectedThread {
      let running = model.openThread?.detail.activeRun != nil
      let queued = running && Message.queues(text, hasFiles: attachments != [], preference: queue, alternate: alternate)
      var request = Command.send(threadId: thread.id, text: text, delivery: queued ? .queue : .auto).request()
      var fields = request.payload.object ?? [:]
      if running && !queued { fields["deliveryIntent"] = "steer" }
      if fresh { fields["freshContext"] = true }
      fields["context"] = records
      fields["attachments"] = attachments
      request.payload = .object(fields)
      return [request]
    }
    guard let first = model.choice, let project = model.composerProject else { return [] }
    let images = files.count { $0.attachment?["type"] == "image" }
    let title = Message.title(text, images: images, fileName: files.first?.name, labels: model.contexts.map(\.label))
    return ([first] + additional.filter { $0.agentId != first.agentId || $0.model != first.model }).map { choice in
      var request = Command.launch(
        projectId: project.id, text: text, model: choice, mode: model.mode, isPlanning: model.isPlanning,
        inNewWorktree: model.inNewWorktree, group: model.startingGroup)
      var fields = request.payload.object ?? [:]
      var initial: [String: JSON] = ["text": JSON(text), "attachments": attachments]
      initial["context"] = records
      fields["initialMessage"] = .object(initial)
      fields["title"] = JSON(title)
      fields["workspaceStrategy"] = workspace(model)
      request.payload = .object(fields)
      return request
    }
  }

  private func workspace(_ model: AppModel) -> JSON {
    if let worktree { return ["type": "existing_worktree", "worktreePath": JSON(worktree)] }
    var fields: [String: JSON] = ["type": "root"]
    guard model.inNewWorktree else {
      fields["branch"] = branch.map(JSON.init)
      return .object(fields)
    }
    fields["type"] = "worktree"
    if let base = branch ?? currentBranch {
      fields["baseRef"] = JSON(base)
      fields["startFromOrigin"] = .bool(base.hasPrefix("origin/") || config?["settings"]?["newWorktreesStartFromOrigin"]?.bool == true)
    }
    return .object(fields)
  }

  func send(_ model: AppModel, alternate: Bool = false, newAfter: Bool = false) async {
    guard model.composerKey == key else { return }
    if let reason = secretBlock(model) { model.problem = reason; return }
    if editing != nil { return await saveEdit(model) }
    guard canSend(model), !isWaitingToSend else { return }
    isWaitingToSend = true
    for wait in Extensions.app.beforeSend { await wait(model) }
    isWaitingToSend = false
    guard model.composerKey == key, canSend(model), let server = model.server else { return }
    let destination = model.destination
    let running = model.openThread?.detail.activeRun != nil
    let contexts = model.contexts + files.compactMap(\.context)
    let (text, records) = Message.compose(model.draft, contexts: contexts)
    guard !text.isEmpty, fits(text, contexts, model) else { return }
    if await runCommand(text, model) { return }
    let input = snapshot(model)
    sending = true
    defer { sending = false }
    let isQueued = running && Message.queues(text, hasFiles: !files.isEmpty || !Self.attachments(of: model.contexts).isEmpty, preference: queue, alternate: alternate)
    if !model.composingNew, !isQueued { model.openThread?.awaitsOwnMessage = true }
    let sumsUp = !keepsHistory && text.lowercased().hasPrefix("/compact") == false && compacting(model) != nil
    if sumsUp, let thread = model.selectedThread {
      var first = Command.send(threadId: thread.id, text: "/compact", delivery: .auto).request()
      var fields = first.payload.object ?? [:]
      fields["idleCompaction"] = "onReturn"
      first.payload = .object(fields)
      guard await model.deliver(first, to: server) != nil else { return }
    }
    var firstThread: String?
    for var request in requests(model, text: text, records: records, alternate: alternate) {
      if sumsUp, var fields = request.payload.object {
        fields["dispatchMode"] = ["type": "queue_after_active"]
        fields["deliveryIntent"] = nil
        request.payload = .object(fields)
      }
      // The same message again reuses its ids, so the server never does the work twice.
      var identity = request.payload.object ?? [:]
      identity["commandId"] = nil
      identity["messageId"] = nil
      let signature = JSON.object(identity)
      if let earlier = retryRequests[signature] { request = earlier }
      else {
        if var fields = request.payload.object, var initial = fields["initialMessage"]?.object {
          initial["messageId"] = JSON(UUID().uuidString.lowercased())
          fields["threadId"] = JSON(UUID().uuidString.lowercased())
          fields["initialMessage"] = .object(initial)
          request.payload = .object(fields)
        }
        retryRequests[signature] = request
      }
      if completed[signature] == nil {
        do { completed[signature] = try await server.deliver(request) }
        catch {
          // A refusal is remembered by id too, so only an unanswered request keeps its own.
          if case ConnectionError.rejected = error { retryRequests[signature] = nil }
          if !(error is CancellationError) { model.problem = error.localizedDescription }
          return
        }
      }
      if firstThread == nil, model.composingNew { firstThread = completed[signature]?["threadId"]?.string }
    }
    completed.removeAll()
    retryRequests.removeAll()
    guard model.composerKey == key else {
      accepted = input
      saveTask?.cancel()
      if !AppModel.isStudio { UserDefaults.standard.removeObject(forKey: storageKey) }
      model.forgetDraft(key)
      return
    }
    guard snapshot(model) == input else { return }
    clear(model)
    additional = []
    guard destination == model.destination else { return }
    if model.composingNew {
      model.forgetDraft(key)
      if !alternate, let firstThread { model.destination = .thread(Ref(server: server.id, id: firstThread)) }
    } else if newAfter { model.newThread() }
    else if alternate && !running { model.step(1) }
  }
}
